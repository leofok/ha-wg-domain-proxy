ARG BUILD_FROM
FROM ${BUILD_FROM}

# Install essential runtime tools, including iproute2 for the 'ip' command
RUN apk add --no-cache wireguard-tools bind-tools iproute2

# Copy the startup script
COPY run.sh /
RUN chmod +x /run.sh

# Set the command to run on container start
CMD [ "/run.sh" ]