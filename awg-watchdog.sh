#!/bin/sh
# Supervised by the LinuxServer custom-services mechanism.
set -u

log() { echo "[awg-watchdog] $*"; }
route_ok() { ip -4 route get 1.1.1.1 | grep -q ' dev wg0 '; }
fresh_handshake() {
    now=$(date +%s)
    awg show wg0 latest-handshakes | awk -v now="$now" '
        $2 > 0 && now >= $2 && now - $2 <= 180 { fresh=1 }
        END { exit !fresh }
    '
}
probe() { route_ok && ping -I wg0 -c 1 -W 3 1.1.1.1 >/dev/null 2>&1; }
healthy() { route_ok && (fresh_handshake || probe); }
guard() { iptables "$1" OUTPUT ! -o wg0 -m addrtype ! --dst-type LOCAL -m comment --comment awg-watchdog-recovery -j REJECT; }
recover() {
    # Block non-tunnel IPv4 output during the link transition.
    guard -C 2>/dev/null || guard -I || return 1
    ip link set wg0 down || log "link down failed"
    ip link set wg0 up || return 1
    route_ok || return 1
    guard -D || return 1
}
failures=0
sleep 30
while :; do
    if ! awg show wg0 >/dev/null 2>&1; then
        failures=0
    elif healthy; then
        failures=0
    else
        failures=$((failures + 1))
        if [ "$failures" -ge 3 ]; then
            log "three failed checks; cycling wg0"
            if recover; then
                sleep 30
                if probe; then log "tunnel recovered"; else log "tunnel still unhealthy"; fi
            else
                log "recovery failed; check link, route and firewall guard"
            fi
            failures=0
            sleep 60
        fi
    fi
    sleep 30
done
