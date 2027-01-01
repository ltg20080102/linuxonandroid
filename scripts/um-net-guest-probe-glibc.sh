#!/bin/sh
# Guest-side network probe for Debian/Armbian (glibc + dhcpcd/curl).
#
# Run as /run/neoproot/init.sh by the rootfs's /um-init through a hostfs
# session, or install it as /um-command.sh in a throw-away rootfs.  It does not
# install a package; the host pushes it into the session directory for one run.
#
# Kernel cmdline metadata (ignored by the kernel, passed to userspace):
#
#   umnet_dns=10.6.6.6   resolver umnet handed to passt (--dns)
#   umnet_ipv6=1         run the IPv6 checks too (umnet --ipv6)
#
# The host must pass passt an MTU no larger than the UML vec0 MTU.  Without
# that, dhcpcd installs DHCP option 26 (65520 from a socket-backed passt) as a
# route MTU and TCP stalls after the first response.  This probe checks the
# route MTU and fails if it is above 1500; use umnet --passt
# ./passt-mtu1500_bionic (see docs/networking-uml.md) or the guest-side
# equivalent ("nooption interface_mtu" in dhcpcd).
#
# Output is marker-based: every check prints NET_<NAME>_OK=1|0 and the last
# line is NET_PROBE_OK=1 only when all required checks passed.  Exit 0 on
# success, 1 on failure.
#
# Test-only writes: /run/systemd/resolve/stub-resolv.conf (tmpfs, through the
# /etc/resolv.conf symlink), /tmp, IPv6 address/route, and dhcpcd's lease/DUID
# under /var/lib/dhcpcd.  Use a throw-away copy of the image.
set -u

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

dns=
want_ipv6=0
for arg in $(cat /proc/cmdline 2>/dev/null); do
    case "$arg" in
    umnet_dns=*) dns=${arg#umnet_dns=} ;;
    umnet_ipv6=1) want_ipv6=1 ;;
    esac
done

fail=0
report() {
    # report NAME 1|0
    if [ "$2" = 1 ]; then
        echo "NET_$1_OK=1"
    else
        echo "NET_$1_OK=0"
        fail=1
    fi
}

echo NET_PROBE_BEGIN
. /etc/os-release 2>/dev/null
echo "GUEST_OS=${PRETTY_NAME:-unknown}"
echo "GUEST_DATE_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "GUEST_DNS=$dns"
echo "GUEST_IPV6_WANTED=$want_ipv6"

ip link set vec0 up 2>&1 || { echo "NET_PROBE_OK=0"; exit 1; }

# ---- DHCP over IPv4 -------------------------------------------------------
# dhcpcd's resolv.conf hook is disabled here: under /um-init there is no
# systemd-resolved, and this image's /usr/sbin/resolvconf points at resolvectl.
# The host supplies the same address to umnet (--dns), which is what passt
# advertises in DHCP.
mkdir -p /run/systemd/resolve
: > /run/systemd/resolve/stub-resolv.conf
dhcpcd -4 -C resolv.conf -C hostname -C ntp -C timesyncd.conf -t 25 vec0 \
    >/tmp/um-net-dhcpcd.log 2>&1
dhcpcd_rc=$?
tail -6 /tmp/um-net-dhcpcd.log
sleep 2
n=0
while [ "$n" -lt 20 ]; do
    ip -4 addr show vec0 | grep -q 'inet 10\.0\.2\.15/' && break
    sleep 1
    n=$((n + 1))
done
dhcp_ok=0
[ "$dhcpcd_rc" = 0 ] &&
    ip -4 addr show vec0 | grep -q 'inet 10\.0\.2\.15/' && dhcp_ok=1
report DHCP "$dhcp_ok"

route_ok=0
ip -4 route | grep -q '^default via 10\.0\.2\.2' && route_ok=1
report ROUTE "$route_ok"

mtu=$(ip -4 route show default 2>/dev/null |
    sed -n 's/.* mtu \([0-9][0-9]*\).*/\1/p' | head -1)
echo "GUEST_ROUTE_MTU=${mtu:-none}"
mtu_ok=1
[ -n "$mtu" ] && [ "$mtu" -gt 1500 ] && mtu_ok=0
report ROUTE_MTU "$mtu_ok"

if [ -n "$dns" ]; then
    printf 'nameserver %s\n' "$dns" > /run/systemd/resolve/stub-resolv.conf
fi
resolver_ok=0
[ -n "$dns" ] &&
    grep -q "^nameserver $dns\$" /etc/resolv.conf 2>/dev/null &&
    resolver_ok=1
report RESOLVER "$resolver_ok"
echo "--- ip addr / route / resolv.conf ---"
ip -4 addr show vec0 2>&1 | cat
ip -4 route 2>&1 | cat
cat /etc/resolv.conf 2>&1

# ---- ICMP -----------------------------------------------------------------
if ping -c 2 -W 3 10.0.2.2 >/tmp/um-net-ping-gw.log 2>&1; then
    ping_gw_ok=1
else
    ping_gw_ok=0
fi
tail -2 /tmp/um-net-ping-gw.log
report PING_GW "$ping_gw_ok"

if ping -c 2 -W 3 1.1.1.1 >/tmp/um-net-ping-inet.log 2>&1; then
    ping_inet_ok=1
else
    ping_inet_ok=0
fi
tail -2 /tmp/um-net-ping-inet.log
report PING_INET "$ping_inet_ok"

# ---- DNS (A via glibc) ----------------------------------------------------
if getent ahostsv4 example.com >/tmp/um-net-dns-a.log 2>&1; then
    dns_a_ok=1
else
    dns_a_ok=0
fi
head -4 /tmp/um-net-dns-a.log
report DNS_A "$dns_a_ok"

# ---- TCP/HTTP(S) over IPv4 ------------------------------------------------
if curl -4 -fsS --connect-timeout 5 -m 30 -o /tmp/um-net-http.html \
        -w 'HTTP4=%{http_code} ip=%{remote_ip} size=%{size_download}\n' \
        http://neverssl.com/ 2>/tmp/um-net-http.err; then
    http_ok=1
else
    http_ok=0
fi
head -c 60 /tmp/um-net-http.html 2>/dev/null
echo
cat /tmp/um-net-http.err 2>/dev/null
report HTTP4 "$http_ok"

if curl -4 -fsS --connect-timeout 5 -m 30 -o /tmp/um-net-https.html \
        -w 'HTTPS4=%{http_code} ip=%{remote_ip} size=%{size_download}\n' \
        https://deb.debian.org/ 2>/tmp/um-net-https.err; then
    https_ok=1
else
    https_ok=0
fi
head -c 60 /tmp/um-net-https.html 2>/dev/null
echo
cat /tmp/um-net-https.err 2>/dev/null
report HTTPS4 "$https_ok"

# ---- Optional IPv6 --------------------------------------------------------
if [ "$want_ipv6" = 1 ]; then
    sysctl -w net.ipv6.conf.vec0.accept_ra=0 >/dev/null 2>&1
    sysctl -w net.ipv6.conf.vec0.accept_dad=0 >/dev/null 2>&1
    ip -6 addr add fd00::2/64 dev vec0 >/dev/null 2>&1
    ip -6 route add default via fe80::1 dev vec0 >/dev/null 2>&1
    sleep 3
    ip -6 addr show vec0 2>&1 | cat
    ip -6 route 2>&1 | cat

    v6_addr_ok=0
    ip -6 addr show vec0 | grep -q 'inet6 fd00::2/64' && v6_addr_ok=1
    report IPV6_ADDR "$v6_addr_ok"

    v6_route_ok=0
    ip -6 route | grep -q '^default via fe80::1' && v6_route_ok=1
    report IPV6_ROUTE "$v6_route_ok"

    if ping -6 -c 2 -W 3 -I vec0 fe80::1 >/tmp/um-net-ping6.log 2>&1; then
        v6_ping_ok=1
    else
        v6_ping_ok=0
    fi
    tail -2 /tmp/um-net-ping6.log
    report IPV6_PING "$v6_ping_ok"

    if getent ahostsv6 example.com >/tmp/um-net-dns-aaaa.log 2>&1; then
        dns_aaaa_ok=1
    else
        dns_aaaa_ok=0
    fi
    head -4 /tmp/um-net-dns-aaaa.log
    report DNS_AAAA "$dns_aaaa_ok"

    if curl -6 -fsS --connect-timeout 5 -m 30 -o /tmp/um-net-https6.html \
            -w 'HTTPS6=%{http_code} ip=%{remote_ip} size=%{size_download}\n' \
            https://deb.debian.org/ 2>/tmp/um-net-https6.err; then
        v6_https_ok=1
    else
        v6_https_ok=0
    fi
    cat /tmp/um-net-https6.err 2>/dev/null
    report HTTPS6 "$v6_https_ok"
else
    echo "NET_IPV6_SKIPPED=1"
fi

dhcpcd -x vec0 >/dev/null 2>&1 || true
if [ "$fail" = 0 ]; then
    echo "NET_PROBE_OK=1"
else
    echo "NET_PROBE_OK=0"
fi
exit "$fail"
