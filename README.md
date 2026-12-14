# HTTP and SOCKS5 Proxies with AmneziaWG

## Overview

This project runs two local proxy servers whose traffic is routed through an AmneziaWG VPN client:

- **AmneziaWG client** establishes the VPN tunnel.
- **Squid** provides an HTTP proxy.
- **Dante** provides a SOCKS5 proxy for TCP connections.

Squid and Dante share the AmneziaWG client's network namespace, so their outbound traffic uses the VPN tunnel.

Both proxies are intentionally published on localhost only:

- HTTP: `http://127.0.0.1:3128`
- SOCKS5: `socks5://127.0.0.1:1080`

Both proxies wait for the AmneziaWG healthcheck on Compose startup and for the wg0 interface before launching. The VPN entrypoint installs a permanent egress firewall before creating wg0.

## Prerequisites

- Docker
- Docker Compose
- An AmneziaWG configuration file at `$project_root/local/wg_confs/wg0.conf`

## Setup

1. Initialize the git submodule:

    ```sh
    git submodule update --init --recursive
    ```

2. Place your AmneziaWG configuration file at `local/wg_confs/wg0.conf`.

   The filename determines the VPN interface name. Keep it `wg0.conf` so that the Dante config's `external: wg0` keeps working.

   See the [AmneziaWG submodule documentation](./docker-amneziawg/README.md) for tunnel configuration and obfuscation parameters.

3. Build and start the services:

    ```sh
    docker compose build
    docker compose up -d
    ```

4. Optionally use the Makefile wrapper:

    ```sh
    make build
    make up
    ```

   The wrapper tries `docker compose` first and falls back to `docker-compose`.

## Usage

Verify the HTTP proxy:

```sh
curl --proxy http://127.0.0.1:3128 http://ifconfig.co
```

Verify the SOCKS5 proxy:

```sh
curl --proxy socks5h://127.0.0.1:1080 http://ifconfig.co
```

Use `socks5h` when the destination hostname should be resolved through the proxy. With `socks5`, curl resolves the hostname locally before connecting to the proxy.

Verify proxy egress geolocation:

```sh
curl --proxy socks5h://127.0.0.1:1080 -s https://ipwho.is | sed 's/,/\n/g' | grep -E '"ip"|"country"|"region"|"city"|"latitude"|"longitude"|"org"|"connection"'
```

The initial Dante configuration supports unauthenticated TCP `CONNECT` requests. UDP forwarding is not enabled.

## Troubleshooting

Check container state and logs:

```sh
docker compose ps
docker compose logs -f awg-client squid dante
```

Check the VPN connection:

```sh
docker exec -it amneziawg awg show
docker exec -it amneziawg awg show wg0
```

Check IPv4 egress inside the VPN network namespace:

```sh
docker exec -it amneziawg wget -4 -qO- http://ifconfig.co
```

If this fails, inspect the tunnel, routes, policy rules, and DNS:

```sh
docker exec -it amneziawg ip addr
docker exec -it amneziawg ip route
docker exec -it amneziawg ip rule
docker exec -it amneziawg cat /etc/resolv.conf
```

Check both proxy listeners in the shared network namespace:

```sh
docker exec -it amneziawg ss -ltnp '( sport = :3128 or sport = :1080 )'
```

Check Docker port publishing:

```sh
docker port amneziawg
docker inspect amneziawg --format '{{json .NetworkSettings.Ports}}'
```

On Docker 29, also check the firewall backend if published ports behave differently from older hosts:

```sh
docker info --format '{{.FirewallBackend}}'
```

## Egress protection and automatic recovery

This stack is intended for a single IPv4 full-tunnel client, with
`AllowedIPs = 0.0.0.0/0`, standard awg-quick automatic routing, a numeric
IPv4 Endpoint in `local/wg_confs/wg0.conf`, and Docker's eth0 interface.
Do not use custom firewall hooks that override its rules. IPv6 remains disabled.

The VPN entrypoint installs an OUTPUT firewall before /init. It allows wg0,
local loopback (except Docker's embedded DNS), marked UDP to the configured
VPN endpoint, and established reply-direction TCP packets from the two
proxy listener ports. All other IPv4 output is rejected. Proxy containers
cannot set socket marks (NET_RAW and NET_ADMIN are dropped). Their resolver
file specifies 1.1.1.1 and 8.8.8.8 directly instead of Docker's embedded
resolver; these requests must also pass through wg0. Client-side DNS
(e.g. curl socks5 rather than socks5h) is outside this protection.

The firewall remains active throughout recovery; it is not controlled by the
watchdog. A lost VPN default route is repaired immediately on detection using
the current fwmark as the table number. If the handshake is stale (180s), or
at least five minutes have passed since the previous probe, the watchdog
sends one ICMP echo via wg0. After three failed checks it cycles the link and
restores the route before testing again. Attempts are rate-limited. The
Docker healthcheck checks the route and HTTP egress every five minutes.
Missing wg0 or missing policy rules are logged, not recreated blindly;
the guard stays active. A VPN server change requires updating the config
and recreating the stack. A blocked ICMP target can cause false recoveries.

### Verification (disruptive; run on the test stack)

Recreate all three containers to ensure the new guard is installed before
proxies start:

```sh
docker compose down
docker compose up -d
docker compose logs -f awg-client
```

Check both proxy URLs in Usage (use socks5h). Confirm the expected VPN IP
and inspect `docker exec amneziawg iptables -S AWG_EGRESS`.
Run `sh tests/fail-closed.sh` to suspend the watchdog temporarily, remove
the VPN route, check that direct and proxied HTTPS attempts and DNS queries fail, then
restore the route and resume the watchdog. The test restores the route
on exit; do not run it during important network work. For a stronger
independent check, capture eth0 in the VPN namespace using host tcpdump;
only marked VPN transport and proxy replies should leave the namespace.
The numeric HTTPS test uses curl -k for transport verification only. To test
automatic route repair independently, leave the watchdog running, delete the
VPN default route again and check for the 'VPN route restored' log message
within the next check cycle. Repeat with a real sleep/resume, check both proxies and their VPN IP
after recovery, and verify that container restart counts have not increased.
Also test cold startup and Docker daemon restart. Do not rely on this
implementation until the tests pass on your Docker/firewall backend.

## Stopping the Services

```sh
docker compose down
```

Or:

```sh
make down
```

## Additional Resources

- [AmneziaWG Docker implementation](./docker-amneziawg/README.md)
- [AmneziaWG protocol](https://github.com/amnezia-vpn/amnezia-client)
- [Dante SOCKS server](https://www.inet.no/dante/)
