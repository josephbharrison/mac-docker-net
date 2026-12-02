#!/bin/sh

dest=${dest:-docker.ovpn}
OVPN_SERVER_SUBNET=${OVPN_SERVER_SUBNET:-169.254.254.0/24}
OVPN_CLIENT_ROUTES=${OVPN_CLIENT_ROUTES:-169.254.192.0/19 169.254.224.0/24}

# 169.254.192.0/19 -> "169.254.192.0 255.255.224.0"
cidr_to_route() {
    net=${1%/*}
    bits=${1#*/}
    mask=$(( (0xffffffff << (32 - bits)) & 0xffffffff ))
    echo "$net $(( (mask >> 24) & 255 )).$(( (mask >> 16) & 255 )).$(( (mask >> 8) & 255 )).$(( mask & 255 ))"
}

# Regenerate when the profile is missing or the network schema changed.
stamp="/local/.ovpn-net"
want="server=$OVPN_SERVER_SUBNET routes=$OVPN_CLIENT_ROUTES comp=none"

if [ ! -f "/local/$dest" ] || [ "$(cat "$stamp" 2>/dev/null)" != "$want" ]; then
    echo "*** REGENERATING ALL CONFIGS ($want) ***"
    set -ex
    rm -rf /etc/openvpn/*
    ovpn_genconfig -u tcp://localhost -s "$OVPN_SERVER_SUBNET" -d
    sed -i 's|^push|#push|' /etc/openvpn/openvpn.conf
    # No compression framing at all: "comp-lzo no" still expects a stub byte that
    # the client never sends, since pushes are disabled above.
    sed -i '/^comp-lzo/d' /etc/openvpn/openvpn.conf
    echo host | ovpn_initpki nopass
    easyrsa --batch build-client-full host nopass
    {
        ovpn_getclient host | sed 's|localhost 1194|localhost 13194|'
        for r in $OVPN_CLIENT_ROUTES; do
            echo "route $(cidr_to_route "$r")"
        done
    } > "/local/$dest"
    echo "$want" > "$stamp"
    set +ex
fi

# Workaround for https://github.com/wojas/docker-mac-network/issues/6
/usr/sbin/iptables -I FORWARD 1 -i tun+ -j ACCEPT

# Workaround for MacOS Sequoia (15.x)
/usr/sbin/iptables -P FORWARD ACCEPT

#### /sbin/iptables -I FORWARD 1 -i tun+ -m conntrack --ctstate NEW,RELATED,ESTABLISHED -j ACCEPT
#### /sbin/iptables -A INPUT -i tun+ -j ACCEPT
#### /sbin/iptables -A FORWARD -i tun+ -j ACCEPT
#### /sbin/iptables -A FORWARD -i tun+ -o eth0 -m state --state RELATED,ESTABLISHED -j ACCEPT
#### /sbin/iptables -A FORWARD -i eth0 -o tun+ -m state --state RELATED,ESTABLISHED -j ACCEPT

exec ovpn_run
