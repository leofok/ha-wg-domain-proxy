#!/command/with-contenv bashio

CONFIG_PATH="/tmp/wg0.conf"
MANAGED_IPS_PATH="/tmp/managed_ips.txt"

# Function: Cleanly shut down the WireGuard interface when the add-on stops
function cleanup() {
    bashio::log.info "Stopping WireGuard interface wg0..."
    if ip link show wg0 > /dev/null 2>&1; then
        wg-quick down "${CONFIG_PATH}"
    fi
    bashio::log.info "Cleanup complete."
}

# Function: Resolve specified domains and return a list of IPs
function resolve_domains() {
    local domains_to_resolve=($@)
    local resolved_ips=()
    for DOMAIN in "${domains_to_resolve[@]}"; do
        IP_LIST=$( (dig +short A "$DOMAIN"; dig +short AAAA "$DOMAIN") )
        for IP in $IP_LIST; do
            if [[ "$IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                resolved_ips+=("${IP}/32")
            elif [[ "$IP" =~ ^[0-9a-fA-F:]+$ ]]; then
                resolved_ips+=("${IP}/128")
            fi
        done
    done
    # Sort and deduplicate the output
    printf "%s\n" "${resolved_ips[@]}" | sort -u
}

# Function: Get the minimum TTL from a list of domains
function get_minimum_ttl() {
    local domains_to_check=($@)
    local min_ttl=86400 # Start with a high default (1 day)
    
    for DOMAIN in "${domains_to_check[@]}"; do
        # Get all TTLs from the answer section of a full dig query
        TTL_LIST=$(dig "$DOMAIN" | awk '/^[^;]/ && $4 ~ /A|AAAA/ {print $2}')
        for TTL in $TTL_LIST; do
            # Ensure it's a number and find the minimum
            if [[ "$TTL" =~ ^[0-9]+$ ]] && [ "$TTL" -lt "$min_ttl" ]; then
                min_ttl=$TTL
            fi
        done
    done

    # Add a small safety buffer and ensure it's not below a safe minimum
    min_ttl=$((min_ttl + 5)) # Add 5 seconds buffer
    if [ "$min_ttl" -lt 60 ]; then
        min_ttl=60 # Set a hard minimum of 60 seconds
    fi

    echo "$min_ttl"
}


# --- Main Program Start ---
trap "cleanup" SIGTERM SIGHUP

# Ensure a clean network environment on every start
bashio::log.info "Ensuring a clean slate by forcefully deleting any stale wg0 interface..."
ip link delete wg0 >/dev/null 2>&1 || true

bashio::log.info "Starting WG Domain Proxy..."

# --- Step 1: Read all parameters from the configuration ---
CLIENT_PRIVATE_KEY=$(bashio::config 'client_private_key')
CLIENT_ADDRESS=$(bashio::config 'client_address')
DNS_SERVER=$(bashio::config 'dns_server')
PEER_PUBLIC_KEY=$(bashio::config 'peer_public_key')
PEER_ENDPOINT=$(bashio::config 'peer_endpoint')
PEER_INTERNAL_ADDRESS=$(bashio::config 'peer_internal_address')
PERSISTENT_KEEPALIVE=$(bashio::config 'persistent_keepalive')
DOMAINS_STRING=$(bashio::config 'domains | join(" ")')
DOMAINS_TO_RESOLVE=($DOMAINS_STRING)
USER_ALLOWED_IPS=($(bashio::config 'peer_allowed_ips[]'))
UPDATE_STRATEGY=$(bashio::config 'update_strategy')
UPDATE_INTERVAL=$(bashio::config 'update_interval')

# --- Step 2: Pre-resolve all domains to be proxied before starting the tunnel ---
bashio::log.info "Pre-resolving domains for initial AllowedIPs list..."
INITIAL_RESOLVED_IPS=$(resolve_domains "${DOMAINS_TO_RESOLVE[@]}")
echo "${INITIAL_RESOLVED_IPS}" > "${MANAGED_IPS_PATH}"
bashio::log.info "Resolved IPs: $(echo ${INITIAL_RESOLVED_IPS} | tr '\n' ' ')"

# --- Step 3: Build the final AllowedIPs list ---
ALL_IPS_ARRAY=()
if bashio::var.has_value "${PEER_INTERNAL_ADDRESS}"; then
    ALL_IPS_ARRAY+=("${PEER_INTERNAL_ADDRESS}")
fi
if [ ${#USER_ALLOWED_IPS[@]} -gt 0 ]; then
    ALL_IPS_ARRAY+=("${USER_ALLOWED_IPS[@]}")
fi
if bashio::var.has_value "${DNS_SERVER}"; then
    bashio::log.info "Adding DNS server ${DNS_SERVER} to AllowedIPs to prevent DNS leaks."
    ALL_IPS_ARRAY+=("${DNS_SERVER}/32")
fi
while IFS= read -r line; do
    if [ -n "$line" ]; then
        ALL_IPS_ARRAY+=("$line")
    fi
done < "${MANAGED_IPS_PATH}"

if [ ${#ALL_IPS_ARRAY[@]} -eq 0 ]; then
    bashio::log.warning "AllowedIPs list is empty. This is only valid if you intend to route all traffic (0.0.0.0/0)."
fi

FINAL_ALLOWED_IPS=$(printf "%s\n" "${ALL_IPS_ARRAY[@]}" | sort -u | tr '\n' ',' | sed 's/,$//')
bashio::log.info "Final initial AllowedIPs: ${FINAL_ALLOWED_IPS}"

# --- Step 4: Generate the config file and start the WireGuard tunnel ---
bashio::log.info "Generating WireGuard config..."
cat > "${CONFIG_PATH}" << EOL
[Interface]
PrivateKey = ${CLIENT_PRIVATE_KEY}
Address = ${CLIENT_ADDRESS}
$(bashio::var.has_value "${DNS_SERVER}" && echo "DNS = ${DNS_SERVER}")

[Peer]
PublicKey = ${PEER_PUBLIC_KEY}
Endpoint = ${PEER_ENDPOINT}
AllowedIPs = ${FINAL_ALLOWED_IPS}
$(bashio::var.has_value "${PERSISTENT_KEEPALIVE}" && echo "PersistentKeepalive = ${PERSISTENT_KEEPALIVE}")
EOL

bashio::log.info "Bringing up wg0 interface..."
if ! wg-quick up "${CONFIG_PATH}"; then
    bashio::log.fatal "Failed to bring up WireGuard interface. Check logs for details."
    exit 1
fi

# --- Step 5: Enter background monitoring mode to periodically update IPs ---
bashio::log.info "WireGuard tunnel is UP. Update strategy set to '${UPDATE_STRATEGY}'."

while true; do
    # Determine the next sleep duration
    sleep_duration=${UPDATE_INTERVAL}
    if [ "${UPDATE_STRATEGY}" == "auto" ]; then
        sleep_duration=$(get_minimum_ttl "${DOMAINS_TO_RESOLVE[@]}")
    fi
    
    bashio::log.info "Next IP check in ${sleep_duration} seconds..."
    sleep "${sleep_duration}"

    bashio::log.info "Performing scheduled IP address check for domains..."
    
    CURRENT_MANAGED_IPS=$(cat "${MANAGED_IPS_PATH}")
    NEW_MANAGED_IPS=$(resolve_domains "${DOMAINS_TO_RESOLVE[@]}")

    if [ -z "${NEW_MANAGED_IPS}" ]; then
        bashio::log.warning "DNS resolution failed or returned empty. Skipping update cycle to preserve existing routes."
        continue
    fi

    if [ "${CURRENT_MANAGED_IPS}" == "${NEW_MANAGED_IPS}" ]; then
        bashio::log.info "No IP changes detected. Current routes are up-to-date."
        continue
    fi

    bashio::log.info "IP address change detected. Updating routes..."

    TO_ADD=$(comm -13 <(echo "${CURRENT_MANAGED_IPS}") <(echo "${NEW_MANAGED_IPS}"))
    TO_REMOVE=$(comm -23 <(echo "${CURRENT_MANAGED_IPS}") <(echo "${NEW_MANAGED_IPS}"))

    # Incrementally update the host's routing table
    for IP in $TO_REMOVE; do
        bashio::log.info "Removing route: ${IP}"
        if [[ "$IP" == *":"* ]]; then
            ip -6 route del "${IP}" dev wg0
        else
            ip route del "${IP}" dev wg0
        fi
    done

    for IP in $TO_ADD; do
        bashio::log.info "Adding route: ${IP}"
        if [[ "$IP" == *":"* ]]; then
            ip -6 route add "${IP}" dev wg0
        else
            ip route add "${IP}" dev wg0
        fi
    done
    
    # Re-build the complete AllowedIPs list from scratch
    bashio::log.info "Re-building complete AllowedIPs list for WireGuard peer..."
    UPDATED_ALL_IPS_ARRAY=()
    if bashio::var.has_value "${PEER_INTERNAL_ADDRESS}"; then
        UPDATED_ALL_IPS_ARRAY+=("${PEER_INTERNAL_ADDRESS}")
    fi
    if [ ${#USER_ALLOWED_IPS[@]} -gt 0 ]; then
        UPDATED_ALL_IPS_ARRAY+=("${USER_ALLOWED_IPS[@]}")
    fi
    if bashio::var.has_value "${DNS_SERVER}"; then
        UPDATED_ALL_IPS_ARRAY+=("${DNS_SERVER}/32")
    fi
    # Add the new set of resolved IPs
    UPDATED_ALL_IPS_ARRAY+=($(echo "${NEW_MANAGED_IPS}"))
    
    FINAL_UPDATED_ALLOWED_IPS=$(printf "%s\n" "${UPDATED_ALL_IPS_ARRAY[@]}" | sort -u | tr '\n' ',' | sed 's/,$//')

    # Update the WireGuard peer with the new complete list in a single command
    bashio::log.info "Updating WireGuard peer configuration..."
    wg set wg0 peer "${PEER_PUBLIC_KEY}" allowed-ips "${FINAL_UPDATED_ALLOWED_IPS}"

    # Update the state file for the next cycle
    echo "${NEW_MANAGED_IPS}" > "${MANAGED_IPS_PATH}"
    bashio::log.info "Routes and peer configuration successfully updated."
done