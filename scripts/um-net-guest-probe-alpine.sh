#!/bin/sh
# Guest-side network probe for Alpine (musl/busybox).
#
# Run as /run/neoproot/init.sh by the rootfs's /um-init through a hostfs
# session, or install it as /um-command.sh in a throw-away rootfs.  It never
# installs a package and it is not part of a rootfs tree: the host side pushes
# it into the session directory for one run.
#
# The kernel command line carries the test metadata:
#
#   umnet_dns=10.6.6.6   the resolver umnet handed to passt (--dns)
#   umnet_ipv6=1         run the IPv6 checks too (umnet --ipv6)
#
# Both are ordinary unknown cmdline parameters: the kernel passes them to user
# space and they are visible in /proc/cmdline.  The umnet bridge itself does
# not read them.
#
# Output is marker-based: every check prints NET_<NAME>_OK=1|0 and the last
# line is NET_PROBE_OK=1 only when all required checks passed.  The process
# exits 0 on success, 1 on failure.
#
# Test-only writes in the guest: /etc/resolv.conf (udhcpc's default script),
# /tmp, and the IPv6 address/route.  Use a throw-away copy of the image.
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
rm -f /etc/resolv.conf
udhcpc -i vec0 -q -n -t 8 -T 2 \
    -s /usr/share/udhcpc/default.script >/tmp/um-net-dhcp.log 2>&1
udhcpc_rc=$?
tail -3 /tmp/um-net-dhcp.log
dhcp_ok=0
[ "$udhcpc_rc" = 0 ] &&
    ip -4 addr show vec0 | grep -q 'inet 10\.0\.2\.15/' && dhcp_ok=1
report DHCP "$dhcp_ok"

route_ok=0
ip -4 route | grep -q '^default via 10\.0\.2\.2' && route_ok=1
report ROUTE "$route_ok"

dhcp_dns_ok=0
[ -n "$dns" ] &&
    grep -q "^nameserver $dns\$" /etc/resolv.conf 2>/dev/null &&
    dhcp_dns_ok=1
report DHCP_DNS "$dhcp_dns_ok"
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

# ---- DNS (A; AAAA only when IPv6 was requested) ---------------------------
nslookup -type=a example.com >/tmp/um-net-dns-a.log 2>&1
tail -6 /tmp/um-net-dns-a.log
dns_a_ok=0
grep -Eq '^Address: [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' /tmp/um-net-dns-a.log &&
    dns_a_ok=1
report DNS_A "$dns_a_ok"

# ---- TCP/HTTP(S) over IPv4 ------------------------------------------------
if wget -T 20 -q -O /tmp/um-net-http.html http://neverssl.com/ 2>/tmp/um-net-http.err; then
    http_ok=1
else
    http_ok=0
fi
head -c 60 /tmp/um-net-http.html 2>/dev/null
echo
cat /tmp/um-net-http.err 2>/dev/null
report HTTP4 "$http_ok"

if wget -T 25 -q -O /tmp/um-net-https.html \
        https://deb.debian.org/debian/README 2>/tmp/um-net-https.err; then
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

    if ping6 -c 2 -W 3 -I vec0 fe80::1 >/tmp/um-net-ping6.log 2>&1; then
        v6_ping_ok=1
    else
        v6_ping_ok=0
    fi
    tail -2 /tmp/um-net-ping6.log
    report IPV6_PING "$v6_ping_ok"

    nslookup -type=aaaa example.com >/tmp/um-net-dns-aaaa.log 2>&1
    tail -6 /tmp/um-net-dns-aaaa.log
    dns_aaaa_ok=0
    grep -Eq '^Address: [0-9a-fA-F:]*:[0-9a-fA-F:]*$' /tmp/um-net-dns-aaaa.log &&
        dns_aaaa_ok=1
    report DNS_AAAA "$dns_aaaa_ok"

    aaaa=$(sed -n 's/^Address: \([0-9a-fA-F:]*:[0-9a-fA-F:]*\)$/\1/p' \
        /tmp/um-net-dns-aaaa.log | head -1)
    echo "GUEST_AAAA=$aaaa"
    v6_http_ok=0
    if [ -n "$aaaa" ] &&
        wget -T 20 -q --header='Host: example.com' \
            -O /tmp/um-net-i6.html "http://[$aaaa]/" 2>/tmp/um-net-i6.err; then
        v6_http_ok=1
    fi
    head -c 60 /tmp/um-net-i6.html 2>/dev/null
    echo
    cat /tmp/um-net-i6.err 2>/dev/null
    report HTTP6 "$v6_http_ok"
else
    echo "NET_IPV6_SKIPPED=1"
fi

if [ "$fail" = 0 ]; then
    echo "NET_PROBE_OK=1"
else
    echo "NET_PROBE_OK=0"
fi
exit "$fail"
