#!/bin/sh
# Install fail-closed IPv4 egress policy before the upstream /init creates wg0.
set -eu
conf=/config/wg_confs/wg0.conf
# This project supports one full-tunnel IPv4 client with a numeric endpoint.
endpoint=$(awk -F= '
    $1 ~ /^[[:space:]]*Endpoint[[:space:]]*$/ {
        sub(/#.*/, "", $2); gsub(/[[:space:]]/, "", $2); print $2
    }
' "$conf")
if ! printf '%s\n' "$endpoint" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+$' ||
   [ "$(printf '%s\n' "$endpoint" | wc -l)" -ne 1 ]; then
    echo "[awg-guard] exactly one numeric IPv4 Endpoint is required" >&2
    exit 1
fi
endpoint_ip=${endpoint%:*}
endpoint_port=${endpoint##*:}
# Keep the existing jump installed on restarts; replace its rules atomically.
if ! iptables -w -S AWG_EGRESS >/dev/null 2>&1; then
    iptables -w -N AWG_EGRESS
fi
jump=
if ! iptables -w -C OUTPUT -j AWG_EGRESS 2>/dev/null; then
    jump="-I OUTPUT 1 -j AWG_EGRESS"
fi
iptables-restore -w --noflush <<EOF
*filter
-F AWG_EGRESS
-A AWG_EGRESS -d 127.0.0.11/32 -j REJECT
-A AWG_EGRESS -o lo -j ACCEPT
-A AWG_EGRESS -o wg0 -j ACCEPT
-A AWG_EGRESS -o eth0 -p udp -d $endpoint_ip --dport $endpoint_port -m mark ! --mark 0 -j ACCEPT
-A AWG_EGRESS -o eth0 -p tcp -m multiport --sports 3128,1080 -m conntrack --ctstate ESTABLISHED --ctdir REPLY -j ACCEPT
-A AWG_EGRESS -j REJECT
$jump
COMMIT
EOF
# No forwarded traffic is needed by these application proxies.
iptables -w -P FORWARD DROP
echo "[awg-guard] permanent egress guard installed"
# Copy rather than bind-mount into custom-services.d: LinuxServer requires
# root-owned executable service files, including on non-root host checkouts.
mkdir -p /custom-services.d
cp /usr/local/bin/awg-watchdog.sh /custom-services.d/awg-watchdog
chown root:root /custom-services.d/awg-watchdog
chmod 755 /custom-services.d/awg-watchdog
exec /init "$@"
