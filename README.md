# Home Assistant WireGuard Domain Proxy Add-on

An intelligent WireGuard proxy for Home Assistant. This add-on automatically routes traffic for specific domains (like cloud APIs) through a VPN, bypassing geo-restrictions without affecting your local network.

## Features

* **Domain-Based Split Tunneling**: Only routes traffic for the domains you specify, leaving the rest of your network traffic untouched.
* **Dynamic IP Updates**: Periodically checks for DNS changes for the specified domains and automatically updates both the system's routing table and WireGuard's allowed IPs.
* **Smart TTL-Based Updates**: Can automatically adjust its IP check frequency based on the lowest DNS TTL of your domains, ensuring both efficiency and responsiveness.
* **Hybrid Startup**: Pre-resolves all domains on startup to ensure routes are immediately active.
* **Self-Contained**: Requires no external dependencies or manual setup on the host system. All logic is contained within the add-on.
* **User-Friendly Configuration**: All settings are managed through the Home Assistant UI.

## Installation

The recommended installation method is by adding the custom repository to your Home Assistant.

1.  In Home Assistant, navigate to **Settings > Add-ons > Add-on Store**.
2.  Click the three-dot menu in the top-right corner and select **"Repositories"**.
3.  Paste the URL of this GitHub repository and click **Add**.
4.  Close the dialog. The "WG Domain Proxy" add-on will now be available in your store.

## Configuration

All settings are configured via the **Configuration** tab in the add-on's UI.

### [Interface] Client Settings
* `client_private_key`: **(Required)** Your client's WireGuard private key.
* `client_address`: **(Required)** The internal VPN IP address for your client (e.g., `10.100.100.2/24`).
* `dns_server`: **(Strongly Recommended)** A public DNS server (e.g., `1.1.1.1`) to prevent DNS leaks, which can cause geo-restriction errors.

### [Peer] Server Settings
* `peer_public_key`: **(Required)** Your WireGuard server's public key.
* `peer_endpoint`: **(Required)** Your server's public connection endpoint (e.g., `my.server.com:51820`).
* `peer_internal_address`: (Recommended) The server's internal VPN IP (e.g., `10.100.100.1/32`). This is useful for debugging and improves connection stability. Can be left blank.
* `peer_allowed_ips`: (Optional) A list of any additional static IP addresses or CIDR ranges you want to route through the VPN.
* `persistent_keepalive`: (Optional) Defaults to `25`. Helps maintain the connection through NAT firewalls.

### Add-on Feature Settings
* `domains`: **(Required)** The list of domains for which traffic should be routed through the VPN.
* `update_strategy`: Choose how often to check for IP updates.
    * `auto` (Default): Intelligently uses the lowest DNS TTL of your domains.
    * `fixed`: Uses the fixed interval defined below.
* `update_interval`: Only used if `update_strategy` is `fixed`. The frequency in seconds to check for IP changes. Defaults to `300` (5 minutes).

## How It Works

1.  **Startup**: The add-on starts and reads your configuration.
2.  **Pre-resolve**: It immediately performs a DNS lookup for all domains listed in the `domains` option.
3.  **Tunnel Creation**: It combines all IPs and uses `wg-quick` to start the tunnel, which correctly sets up both WireGuard's internal list and the system's routing table.
4.  **Monitoring Loop**: The add-on enters a background loop, waiting for the next update cycle based on your chosen strategy.
5.  **Dynamic Updates**: During each check, it compares the new IP list with the previous one. If any IPs have changed, it first updates the system's routing table (`ip route add/del`) and then atomically replaces the entire `AllowedIPs` list in the WireGuard peer configuration, ensuring they always stay in sync.

## Troubleshooting

### "User location is not supported" Error

This error almost always indicates a **DNS Leak** or an **Authentication Leak**.

1.  **Set the `dns_server` option**: While this option is optional for the add-on to run, it is the **required solution** for this specific error. Set it to a public DNS server like `1.1.1.1` to force all DNS queries through the VPN tunnel.
2.  **Add Authentication Domains**: For some services, you may need to route their authentication domains as well. For Google, this can include `www.googleapis.com` and `accounts.google.com`.
3.  **Restart the Add-on**: After changing any settings, you must click **Save** and then **Restart** the add-on.