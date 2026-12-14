#!/bin/sh
# LinuxServer supervised custom service. Never changes the firewall.
set -u

log() { echo "[awg-watchdog] $*"; }
route_ok() { ip -4 route get 1.1.1.1 2>/dev/null | grep -q ' dev wg0 '; }
fresh_handshake() {
    now=$(date +%s)
    awg show wg0 latest-handshakes | awk -v now="$now" '
        $2 > 0 && now >= $2 && now - $2 <= 180 { fresh=1 }
        END { exit !fresh }
    '
}
probe() { route_ok && ping -I wg0 -c 1 -W 3 1.1.1.1 >/dev/null 2>&1; }
repair_route() {
    mark=$(awg show wg0 fwmark) || return 1
    case "$mark" in
        0x*) ;;
        *) log "unsupported or missing fwmark"; return 1 ;;
    esac
    table=$((mark))
    [ "$table" -gt 0 ] || return 1
    # Only repair the standard wg-quick full-tunnel routing table.
    awg show wg0 allowed-ips | grep -qw '0.0.0.0/0' || return 1
    ip -4 rule show | grep -Fq "fwmark $mark lookup $table" || {
        log "policy rule missing; leaving guard active"
        return 1
    }
    ip -4 route replace default dev wg0 table "$table" || return 1
    route_ok
}
recover() {
    ip link set wg0 down || return 1
    ip link set wg0 up || return 1
    repair_route
}
# PID is exposed only for the documented controlled fault test.
echo "$$" > /run/awg-watchdog.pid
failures=0
last_probe=0
sleep 30
while :; do
    if ! awg show wg0 >/dev/null 2>&1; then
        log "wg0 missing; waiting for upstream service"
        failures=0
    else
        if ! route_ok; then
            log "VPN route missing; repairing"
            if ip link set wg0 up && repair_route; then
                log "VPN route restored"
                last_probe=0
            else
                log "route repair failed; egress guard remains active"
            fi
        fi
        now=$(date +%s)
        # Probe periodically even with a fresh handshake; retry failures
        # on each iteration. A stale handshake triggers an earlier probe.
        if ! route_ok || [ "$failures" -gt 0 ] || [ "$last_probe" -eq 0 ] ||
           [ "$now" -lt "$last_probe" ] || [ "$((now-last_probe))" -ge 300 ] ||
           ! fresh_handshake; then
            last_probe=$now
            if probe; then
                failures=0
            else
                failures=$((failures + 1))
            fi
        fi
        if [ "$failures" -ge 3 ]; then
            log "three failed checks; cycling wg0"
            if recover; then
                sleep 30
                if probe; then log "tunnel recovered"; else log "tunnel still unhealthy"; fi
            else
                log "recovery failed; egress guard remains active"
            fi
            failures=0
            last_probe=0
            sleep 60
        fi
    fi
    sleep 30
done
