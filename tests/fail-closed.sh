#!/bin/sh
# Run only against the test stack: temporarily disrupts VPN routing.
set -eu
c=amneziawg
mark=$(docker exec "$c" awg show wg0 fwmark)
table=$((mark))
[ "$table" -gt 0 ]
pid=$(docker exec "$c" cat /run/awg-watchdog.pid)
docker exec "$c" iptables -C OUTPUT -j AWG_EGRESS
docker exec "$c" ip -4 route get 1.1.1.1 | grep -q ' dev wg0 '
# Ensure the same numeric HTTPS target works before breaking the route.
docker exec "$c" curl --noproxy '*' -ksS -m 10 -o /dev/null https://1.1.1.1/
curl --noproxy '' -ksS -m 10 -o /dev/null -x http://127.0.0.1:3128 https://1.1.1.1/
curl --noproxy '' -ksS -m 10 -o /dev/null --socks5-hostname 127.0.0.1:1080 https://1.1.1.1/
# Check DNS and egress by name too.
curl --noproxy '' -fsS -m 10 -x http://127.0.0.1:3128 https://ifconfig.co
curl --noproxy '' -fsS -m 10 --socks5-hostname 127.0.0.1:1080 https://ifconfig.co
cleanup() {
    docker exec "$c" ip -4 route replace default dev wg0 table "$table" ||
        echo "ERROR: restore VPN route manually" >&2
    docker exec "$c" kill -CONT "$pid" ||
        echo "ERROR: resume watchdog manually" >&2
}
trap cleanup EXIT
trap 'exit 1' INT TERM
docker exec "$c" kill -STOP "$pid"
docker exec "$c" ip -4 route del default dev wg0 table "$table"
if docker exec "$c" ip -4 route get 1.1.1.1 | grep -q ' dev wg0 '; then
    echo "ERROR: fault injection did not remove the VPN route" >&2
    exit 1
fi
# Numeric target avoids interpreting a DNS failure as proof of TCP blocking.
blocked() {
    if "$@"; then echo "ERROR: request succeeded without VPN route" >&2; exit 1; fi
}
blocked docker exec "$c" curl --noproxy '*' -ksS -m 5 https://1.1.1.1/
blocked curl --noproxy '' -ksS -m 5 -x http://127.0.0.1:3128 https://1.1.1.1/
blocked curl --noproxy '' -ksS -m 5 --socks5-hostname 127.0.0.1:1080 https://1.1.1.1/
blocked docker exec "$c" timeout 5 nslookup example.com 1.1.1.1
blocked docker exec "$c" timeout 5 nslookup example.com 127.0.0.11
echo "Guard counters (verify rejected packets):"
docker exec "$c" iptables -nvL AWG_EGRESS
echo "PASS: requests failed with route removed; independent packet capture recommended"
