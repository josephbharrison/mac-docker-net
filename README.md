# Mac Docker Networking
Container network and IP access on MacOS

## Features
- Container access by name or IP address
- Proxy and openvpn servers included
- Openvpn profile generation, with the macOS OpenVPN client run as a system service
- Works alongside corporate VPNs that claim all of RFC1918 (see Network schema)
- Apple silicon support
- Does not require `Docker Desktop for Mac`

## Prerequisites
- [Homebrew](https://brew.sh). The installer adds [Colima](https://github.com/abiosoft/colima), the Docker CLI, buildx, compose and the `openvpn` client.

## Installation (one-time setup)
```sh
./docker-net.sh -i
```
This installs the Homebrew packages, copies `extras/colima.yaml` to `~/.colima/default/colima.yaml` (backing up a different existing one), starts Colima at login with `brew services`, builds and starts the proxy and openvpn servers, and installs the `com.mac-docker-net.openvpn` LaunchDaemon, which keeps the macOS client connected to `compose/docker-for-mac.ovpn`.

Steps that need root (the LaunchDaemon, `/etc/hosts`) work with password-protected sudo: you are prompted once. To run without a prompt, set `SUDO_PASS_CMD` to a command that prints the password on its first line:
```sh
SUDO_PASS_CMD='pass machine/my-mac' ./docker-net.sh -i
```

Behind a TLS-inspecting proxy (for example Netskope), image builds need its CA. `docker-net.sh` passes `~/.config/certs/netskope.pem` as a build secret when it exists; set `EXTRA_CA_CERT` to use another file.

## Network schema
All ranges live in `169.254.128.0/17` (`network.env`, kept in sync with `extras/colima.yaml`), because corporate VPN clients that claim all of RFC1918 drop traffic to Docker networks in `10/8`, `172.16/12` or `192.168/16`, even with a more specific route.

| Use | Range |
|---|---|
| Docker address pool (`/24` per network) | `169.254.192.0/19` |
| `mac-docker-net` network | `169.254.192.0/24` |
| Docker default bridge (`docker0`) | `169.254.224.1/24` |
| OpenVPN tunnel | `169.254.254.0/24` |

`169.254.0.0/17` is left for a home LAN. Colima's `network.address` stays off, and Docker's `allow-direct-routing` is on so routed traffic from the tunnel reaches containers (Docker 28+ drops it otherwise). The openvpn container regenerates its config and the client profile when `network.env` changes.

## Usage
```
Usage: docker-net.sh [OPTIONS]

Options:
    -i    Install (Homebrew packages, Colima config, build, start, OpenVPN client daemon)
    -b    Build openvpn and proxy
    -s    Start containers and the OpenVPN client [default]
    -x    Stop the OpenVPN client and containers
    -H    Update container entries in /etc/hosts
    -l    Update /etc/hosts entries and lo0 alias (not recommended)
    -h    This help message
```
## Credits
- [ix-ai/openvpn](https://github.com/ix-ai/openvpn)
- [wojas/docker-mac-network](https://github.com/wojas/docker-mac-network)
- [kylemanna/docker-openvpn](https://github.com/kylemanna/docker-openvpn)
