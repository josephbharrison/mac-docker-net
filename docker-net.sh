#!/bin/bash

opt=$1

[[ -f ~/.profile ]] && source ~/.profile

proj_home="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
cd "$proj_home" || exit 1
[[ -f venv/bin/activate ]] && source venv/bin/activate

[[ -z $opt ]] && opt="-s"

if [[ $opt == "-h" || $opt == "--help" ]];then
  echo "
Usage: docker-net.sh [OPTIONS]

Options:
    -i    Install (Homebrew packages, Colima config, build, start, OpenVPN client daemon)
    -b    Build
    -s    Start containers and the OpenVPN client [default]
    -x    Stop the OpenVPN client and containers
    -l    Update /etc/hosts entries and lo0 alias
    -H    Update /etc/hosts entries only
    -h    Help message

Network schema: network.env (169.254.128.0/17, off RFC1918 for corporate VPNs).

sudo: steps that need root (OpenVPN client daemon, /etc/hosts, lo0 aliases) work with password-protected
sudo. You are prompted once for your password. To avoid the prompt, set
SUDO_PASS_CMD to a command that prints the password on its first line, e.g.
  SUDO_PASS_CMD='pass machine/\$(hostname -s)' ./docker-net.sh -H
"
  exit 0
fi

set -a
source "$proj_home/network.env"
set +a

export PROJECT=mac-docker-net

# Optional TLS-inspection CA (e.g. Netskope) passed to image builds as the extra_ca secret.
if [[ -z $EXTRA_CA_CERT && -s ~/.config/certs/netskope.pem ]]; then
  EXTRA_CA_CERT=~/.config/certs/netskope.pem
fi
export EXTRA_CA_CERT=${EXTRA_CA_CERT:-/dev/null}

# [[ $(uname -a | grep -c "arm64") -gt 0 ]] &&  export DOCKER_DEFAULT_PLATFORM=linux/amd64
[[ $(uname -a | grep -c "arm64") -gt 0 ]] &&  export DOCKER_DEFAULT_PLATFORM=linux/arm64

# Run a command as root, with or without a sudo password.
as_root() {
  if [[ -n $SUDO_PASS_CMD ]]; then
    eval "$SUDO_PASS_CMD" | head -1 | sudo -S -p '' "$@"
  else
    sudo "$@"
  fi
}

compose() {
  docker compose -f docker-network.yml -f docker-compose.yml -p $PROJECT "$@"
}

# macOS OpenVPN client (Homebrew openvpn) run as a LaunchDaemon on the generated profile
client_label=com.mac-docker-net.openvpn
client_plist=/Library/LaunchDaemons/$client_label.plist
client_profile=$proj_home/compose/docker-for-mac.ovpn
client_log=/var/log/mac-docker-net-openvpn.log

# Wait until the openvpn container has (re)generated the profile for network.env.
wait_for_profile() {
  local want="server=$OVPN_SERVER_SUBNET routes=$OVPN_CLIENT_ROUTES comp=none"
  # run.sh only regenerates at container start; restart a running server with a stale profile.
  if [[ "$(cat compose/.ovpn-net 2>/dev/null)" != "$want" ]]; then
    (cd compose && compose restart openvpn)
  fi
  echo "Waiting for the OpenVPN profile..."
  for _ in $(seq 90); do
    [[ -f $client_profile && "$(cat compose/.ovpn-net 2>/dev/null)" == "$want" ]] && return 0
    sleep 2
  done
  echo "Timed out waiting for $client_profile ($want); check: docker logs openvpn.$PROJECT" >&2
  return 1
}

install_client() {
  local tmp
  tmp=$(mktemp)
  cat > "$tmp" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$client_label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(brew --prefix)/opt/openvpn/sbin/openvpn</string>
    <string>--config</string>
    <string>$client_profile</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$client_log</string>
  <key>StandardErrorPath</key>
  <string>$client_log</string>
</dict>
</plist>
EOF
  if ! cmp -s "$tmp" "$client_plist"; then
    stop_client
    as_root install -m 644 -o root -g wheel "$tmp" "$client_plist"
  fi
  rm -f "$tmp"
}

client_loaded() {
  launchctl print system/$client_label &> /dev/null
}

# (Re)start so a regenerated profile is picked up.
start_client() {
  if [[ ! -f $client_plist ]]; then
    echo "OpenVPN client not installed; run: $0 -i"
    return 0
  fi
  if client_loaded; then
    as_root launchctl kickstart -k system/$client_label
  else
    as_root launchctl bootstrap system "$client_plist"
  fi
  echo "OpenVPN client started ($client_label, log: $client_log)"
}

stop_client() {
  client_loaded && as_root launchctl bootout system/$client_label
  return 0
}

if [[ $opt == "-H" || $opt == "-l" ]];then

  ansible --version > /dev/null 2>&1 || brew install ansible
  echo '[defaults]' > ansible.cfg
  echo "interpreter_python=$(command -v python3 || command -v python)" >> ansible.cfg

  # Become (sudo) for /etc/hosts: password command, passwordless sudo, or prompt.
  # Checked before any sudo call caches a timestamp that ansible can't reuse.
  become_args=(-b)
  become_file=""
  if [[ -n $SUDO_PASS_CMD ]]; then
    become_file=$(mktemp)
    chmod 600 "$become_file"
    eval "$SUDO_PASS_CMD" | head -1 > "$become_file"
    become_args+=(--become-password-file "$become_file")
  elif ! sudo -n true 2>/dev/null; then
    become_args+=(-K)
  fi

  echo '[containers]' > inventory
  for container_id in $(docker ps --format '{{.ID}}')
  do
    container_ip=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' ${container_id})
    container_name=$(docker inspect --format '{{.Name}}' ${container_id} | tr -d '/')
    # Host-network containers have no IP (Docker 29 prints "invalid IP" for it).
    [[ -z $container_ip || $container_ip == "invalid IP" ]] && container_ip=127.0.0.1
    echo "${container_name} host=${container_name} ip=${container_ip}" >> inventory
    if [[ $opt == "-l" ]];then
      as_root ifconfig lo0 alias ${container_ip}/20
    fi
  done

  ansible-playbook -i inventory playbook.yml "${become_args[@]}"
  rc=$?
  [[ -n $become_file ]] && rm -f "$become_file"
  sudo -k
  [[ $rc -ne 0 ]] && exit $rc

fi

# Install prerequisites and the Colima config
if [[ $opt == "-i" ]];then
  for pkg in colima docker docker-buildx docker-compose openvpn; do
    brew list --formula $pkg &> /dev/null || brew install $pkg
  done

  # Let the docker CLI find the Homebrew buildx/compose plugins
  mkdir -p ~/.docker/cli-plugins
  ln -sfn "$(brew --prefix)/opt/docker-buildx/bin/docker-buildx" ~/.docker/cli-plugins/docker-buildx
  ln -sfn "$(brew --prefix)/opt/docker-compose/bin/docker-compose" ~/.docker/cli-plugins/docker-compose

  colima_cfg=~/.colima/default/colima.yaml
  mkdir -p ~/.colima/default
  colima_changed=0
  if [[ -f $colima_cfg ]] && ! cmp -s extras/colima.yaml $colima_cfg; then
    cp $colima_cfg $colima_cfg.bak.$(date +%Y%m%d%H%M%S)
    colima_changed=1
  fi
  cp extras/colima.yaml $colima_cfg
  # Start Colima at login (and now) through brew services; restart to apply a changed config.
  if brew services list | grep -qE '^colima +started'; then
    [[ $colima_changed == 1 ]] && brew services restart colima
  else
    colima stop &> /dev/null
    brew services start colima
  fi
  # Wait for the Docker API itself; colima status can report ready before the context switches.
  for _ in $(seq 90); do
    docker context use colima &> /dev/null && docker info &> /dev/null && break
    sleep 2
  done
  docker info &> /dev/null || { echo "Docker (Colima) did not come up" >&2; exit 1; }
fi

# Build openvpn and configure network
if [[ $opt == "-b" || $opt == "-i" ]];then
  (
    cd openvpn
    docker buildx build --load --secret id=extra_ca,src="$EXTRA_CA_CERT" . -t openvpn
  )
  cd compose
  current_subnet=$(docker network inspect --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' $PROJECT 2>/dev/null)
  if [[ -n $current_subnet && $current_subnet != "$DOCKER_NET_SUBNET" ]]; then
    echo "Recreating network $PROJECT ($current_subnet -> $DOCKER_NET_SUBNET)"
    compose down
    docker network rm $PROJECT
    current_subnet=""
  fi
  [[ -z $current_subnet ]] && docker network create --subnet "$DOCKER_NET_SUBNET" --gateway "$DOCKER_NET_GATEWAY" $PROJECT
  compose build
  cd "$proj_home"
fi

# Start docker network and the macOS OpenVPN client
if [[ $opt == "-s" || $opt == "-i" ]];then
  cd compose
  compose up -d
  cd "$proj_home"
  wait_for_profile || exit 1
  [[ $opt == "-i" ]] && install_client
  start_client
fi

# Stop the macOS OpenVPN client and docker network
if [[ $opt == "-x" ]];then
  stop_client
  cd compose
  compose stop
  cd "$proj_home"
fi

exit 0
