#!/usr/bin/env bash
# Ubuntu amd64 one-click installer for tsubasa-tun v1.310.34 (wire protocol 2)
# Matched to BettboxCore-windows-amd64-tsubasa-v1.310.34.zip
#
# License notice: tsubasa is PolyForm Noncommercial 1.0.0.
# For personal, non-commercial use only.
#
# Usage (interactive):
#   sudo bash install-tsubasa-server.sh
#
# Usage (non-interactive example):
#   sudo NONINTERACTIVE=1 PORT=15300 PASSWORD='your-strong-password' OBFS=true FEC=true bash install-tsubasa-server.sh
#
# Uninstall:
#   sudo bash install-tsubasa-server.sh --uninstall

set -euo pipefail

TSUBASA_REPO="https://github.com/AFK-in-RL/tsubasa.git"
TSUBASA_TAG="${TSUBASA_TAG:-v1.310.34}"
GO_MIN_MINOR="27"
GO_MIN_PATCH="3"
GO_INSTALL_VER="${GO_INSTALL_VER:-1.27.5}"
BIN_PATH="/usr/local/bin/tsubasa-tun"
ETC_DIR="/etc/tsubasa"
TOML_PATH="${ETC_DIR}/exit.toml"
ENV_PATH="${ETC_DIR}/tun.env"
CLIENT_YAML_PATH="${ETC_DIR}/bettbox-node.yaml"
SERVICE_PATH="/etc/systemd/system/tsubasa-tun.service"
SRC_DIR="/usr/local/src/tsubasa"

log()  { printf '[tsubasa-install] %s\n' "$*"; }
warn() { printf '[tsubasa-install] WARN: %s\n' "$*" >&2; }
die()  { printf '[tsubasa-install] ERROR: %s\n' "$*" >&2; exit 1; }

require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "Please run as root (e.g. sudo bash $0)."
  fi
}

check_platform() {
  local arch
  arch="$(uname -m)"
  if [[ "$arch" != "x86_64" && "$arch" != "amd64" ]]; then
    die "This script targets Ubuntu amd64 (x86_64), detected: ${arch}"
  fi
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != "ubuntu" && "${ID_LIKE:-}" != *"debian"* && "${ID_LIKE:-}" != *"ubuntu"* ]]; then
      warn "Detected OS '${PRETTY_NAME:-unknown}', proceeding anyway (script is tuned for Ubuntu amd64)."
    else
      log "Detected OS: ${PRETTY_NAME:-ubuntu} (${arch})"
    fi
  fi
  if [[ ! -e /dev/net/tun ]]; then
    warn "/dev/net/tun not found; attempting modprobe tun..."
    modprobe tun || warn "Could not load tun module; ensure TUN is enabled in your VPS kernel."
  fi
}

uninstall_all() {
  require_root
  log "Stopping and removing tsubasa-tun service..."
  systemctl disable --now tsubasa-tun.service 2>/dev/null || true
  rm -f "$SERVICE_PATH"
  systemctl daemon-reload 2>/dev/null || true
  rm -f "$BIN_PATH"
  if [[ "${PURGE:-0}" == "1" ]]; then
    rm -rf "$ETC_DIR" "$SRC_DIR"
    log "Purged ${ETC_DIR} and ${SRC_DIR}."
  else
    log "Kept config in ${ETC_DIR} (set PURGE=1 to remove config and source)."
  fi
  log "Uninstall complete."
  exit 0
}

prompt_default() {
  local var_name="$1"
  local prompt_text="$2"
  local default_val="$3"
  local current="${!var_name:-}"
  if [[ "${NONINTERACTIVE:-0}" == "1" ]]; then
    printf -v "$var_name" '%s' "${current:-$default_val}"
    return
  fi
  local input=""
  read -r -p "${prompt_text} [${current:-$default_val}]: " input
  if [[ -n "$input" ]]; then
    printf -v "$var_name" '%s' "$input"
  else
    printf -v "$var_name" '%s' "${current:-$default_val}"
  fi
}

norm_bool() {
  case "${1,,}" in
    1|true|yes|y|on)  echo "true" ;;
    0|false|no|n|off) echo "false" ;;
    *) die "Invalid boolean value '$1' (expected true/false)." ;;
  esac
}

gen_password() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 | tr -d '=+/\n' | cut -c1-28
  else
    head -c 32 /dev/urandom | base64 | tr -d '=+/\n' | cut -c1-28
  fi
}

install_deps() {
  log "Installing required system packages..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  apt-get install -y --no-install-recommends \
    ca-certificates curl git iptables iproute2 tar gzip
}

go_version_ok() {
  local go_bin="$1"
  [[ -x "$go_bin" ]] || return 1
  local raw
  raw="$("$go_bin" version 2>/dev/null | awk '{print $3}')"
  [[ "$raw" =~ ^go([0-9]+)\.([0-9]+)(\.([0-9]+))? ]] || return 1
  local major="${BASH_REMATCH[1]}"
  local minor="${BASH_REMATCH[2]}"
  local patch="${BASH_REMATCH[4]:-0}"
  if (( major > 1 )); then return 0; fi
  if (( major == 1 && minor > GO_MIN_MINOR )); then return 0; fi
  if (( major == 1 && minor == GO_MIN_MINOR && patch >= GO_MIN_PATCH )); then return 0; fi
  return 1
}

ensure_go() {
  local go_bin=""
  if command -v go >/dev/null 2>&1 && go_version_ok "$(command -v go)"; then
    go_bin="$(command -v go)"
  elif go_version_ok "/usr/local/go/bin/go"; then
    go_bin="/usr/local/go/bin/go"
  else
    log "Installing Go ${GO_INSTALL_VER} (linux/amd64) to /usr/local/go..."
    local tmp_tgz="/tmp/go${GO_INSTALL_VER}.linux-amd64.tar.gz"
    curl -fsSL "https://go.dev/dl/go${GO_INSTALL_VER}.linux-amd64.tar.gz" -o "$tmp_tgz"
    rm -rf /usr/local/go
    tar -C /usr/local -xzf "$tmp_tgz"
    rm -f "$tmp_tgz"
    go_bin="/usr/local/go/bin/go"
    go_version_ok "$go_bin" || die "Installed Go binary failed version check."
  fi
  export GO_BIN="$go_bin"
  export PATH="$(dirname "$go_bin"):$PATH"
  log "Using Go: $("$GO_BIN" version)"
}

build_tsubasa_tun() {
  log "Fetching tsubasa ${TSUBASA_TAG}..."
  if [[ -d "${SRC_DIR}/.git" ]]; then
    git -C "$SRC_DIR" fetch --depth 1 --tags origin "refs/tags/${TSUBASA_TAG}:refs/tags/${TSUBASA_TAG}"
    git -C "$SRC_DIR" checkout --force "refs/tags/${TSUBASA_TAG}"
  else
    rm -rf "$SRC_DIR"
    mkdir -p "$(dirname "$SRC_DIR")"
    git clone --depth 1 --branch "$TSUBASA_TAG" "$TSUBASA_REPO" "$SRC_DIR"
  fi

  log "Building static linux/amd64 binary tsubasa-tun..."
  (
    cd "$SRC_DIR"
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
      "$GO_BIN" build -trimpath -ldflags='-s -w' -o "${BIN_PATH}.tmp" ./cmd/tsubasa-tun
  )
  chmod 0755 "${BIN_PATH}.tmp"
  mv -f "${BIN_PATH}.tmp" "$BIN_PATH"
  log "Installed ${BIN_PATH}: $("$BIN_PATH" -version 2>&1 || true)"
}

detect_public_ip() {
  local ip=""
  for url in "https://api.ipify.org" "https://ifconfig.me/ip" "https://icanhazip.com"; do
    ip="$(curl -fsS --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "$ip"
      return
    fi
  done
  echo "YOUR_SERVER_IP"
}

write_configs() {
  mkdir -p "$ETC_DIR"
  chmod 0700 "$ETC_DIR"

  local listen_val=":${PORT}"
  local tun_addr_val="$TUN_ADDR"
  if [[ "$WITH_IPV6" == "true" && "$tun_addr_val" != *","* ]]; then
    tun_addr_val="${tun_addr_val},fd09::1/64"
  fi

  local obfs_in_toml="$OBFS"
  if [[ -n "$LOOK" ]]; then
    obfs_in_toml="false"
  fi

  {
    echo "# /etc/tsubasa/exit.toml — generated for tsubasa ${TSUBASA_TAG} (wire protocol 2)"
    echo "# Compatible with BettboxCore-windows-amd64-tsubasa-v1.310.34.zip"
    echo "mode = \"server\""
    echo "listen = \"${listen_val}\""
    echo "tun = \"${TUN_NAME}\""
    echo "tun-addr = \"${tun_addr_val}\""
    echo "tun-mtu = ${TUN_MTU}"
    echo "mtu = ${MAX_WIRE}"
    echo "window = \"${WINDOW}\""
    echo "policy = \"${POLICY}\""
    echo "transport = \"${TRANSPORT}\""
    echo "streams = ${STREAMS}"
    echo "gateway = ${GATEWAY}"
    echo "multi = ${MULTI}"
    echo "client-to-client = ${CLIENT_TO_CLIENT}"
    echo "obfs = ${obfs_in_toml}"
    echo "obfs-prefix = \"${OBFS_PREFIX}\""
    if [[ -n "$LOOK" ]]; then
      echo "look = \"${LOOK}\""
      if [[ -n "$LOOK_SITE" ]]; then
        echo "look-site = \"${LOOK_SITE}\""
      fi
    fi
    echo "fec = ${FEC}"
    echo "fec-gen = ${FEC_GEN}"
    echo "fec-min = ${FEC_MIN}"
    echo "fec-target = ${FEC_TARGET}"
    echo "harq = ${HARQ}"
    echo "cc = ${CC}"
    echo "reorder = ${REORDER}"
    echo "idle = \"${IDLE}\""
    echo "tail-repair = ${TAIL_REPAIR}"
    echo "conn-window = \"${CONN_WINDOW}\""
    if [[ -n "$MAX_RATE" ]]; then
      echo "max-rate = \"${MAX_RATE}\""
    fi
  } > "$TOML_PATH"
  chmod 0600 "$TOML_PATH"

  {
    echo "# /etc/tsubasa/tun.env (chmod 600, owned by root)"
    echo "TSUBASA_PASSWORD=${PASSWORD}"
    echo "TSUBASA_FLAGS=-config ${TOML_PATH}"
  } > "$ENV_PATH"
  chmod 0600 "$ENV_PATH"

  cat <<'UNIT' > "$SERVICE_PATH"
[Unit]
Description=tsubasa TUN VPN server (v1.310.34 / wire protocol 2)
Documentation=https://github.com/AFK-in-RL/tsubasa
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
EnvironmentFile=/etc/tsubasa/tun.env
ExecStart=/usr/local/bin/tsubasa-tun $TSUBASA_FLAGS
Restart=on-failure
RestartSec=5s
KillSignal=SIGTERM
TimeoutStopSec=20s
LimitNOFILE=1048576

AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW
DeviceAllow=/dev/net/tun rw
NoNewPrivileges=yes

# ProtectKernelTunables must stay OFF when gateway = true (writes ip_forward).
ProtectHome=yes
ProtectControlGroups=yes
RestrictNamespaces=yes
LockPersonality=yes

[Install]
WantedBy=multi-user.target
UNIT
  chmod 0644 "$SERVICE_PATH"

  # Determine sample client port (if PORT is a range like 15300-15307, use the first port).
  local client_port="${PORT%%-*}"
  local public_ip
  public_ip="$(detect_public_ip)"

  {
    echo "# Paste into Bettbox / BettboxCore config.yaml under proxies:"
    echo "proxies:"
    echo "  - name: \"tsubasa-${public_ip}\""
    echo "    type: tsubasa-tun"
    echo "    server: ${public_ip}"
    echo "    port: ${client_port}"
    echo "    password: \"${PASSWORD}\""
    echo "    udp: true"
    echo "    transport: ${TRANSPORT}"
    echo "    mtu: ${TUN_MTU}"
    echo "    max-wire: ${MAX_WIRE}"
    echo "    window: ${WINDOW}"
    echo "    policy: ${POLICY}"
    if [[ "$STREAMS" == "true" ]]; then
      echo "    streams: true"
    else
      echo "    streams: false"
      echo "    ip: \"10.9.0.2/24\""
      if [[ "$WITH_IPV6" == "true" ]]; then
        echo "    ipv6: \"fd09::2/64\""
      fi
    fi
    if [[ -n "$LOOK" ]]; then
      echo "    obfs: false"
      echo "    look: ${LOOK}"
      echo "    look-name: \"${LOOK_NAME:-example.com}\""
    else
      echo "    obfs: ${OBFS}"
      echo "    obfs-prefix: ${OBFS_PREFIX}"
    fi
    echo "    fec: ${FEC}"
    echo "    fec-gen: ${FEC_GEN}"
    echo "    fec-min: ${FEC_MIN}"
    echo "    fec-target: ${FEC_TARGET}"
    echo "    harq: ${HARQ}"
    echo "    cc: ${CC}"
    echo "    reorder: ${REORDER}"
    echo "    keepalive: 15s"
    echo "    handshake-timeout: 15s"
  } > "$CLIENT_YAML_PATH"
  chmod 0600 "$CLIENT_YAML_PATH"
}

maybe_open_ufw() {
  if [[ "$OPEN_UFW" != "true" ]]; then
    return
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    local ufw_port="${PORT//-/:}"
    log "Allowing UDP port ${ufw_port} in ufw..."
    ufw allow "${ufw_port}/udp" comment "tsubasa-tun"
  else
    log "ufw is not active; remember to open UDP ${PORT} in your cloud firewall/security group."
  fi
}

start_service() {
  log "Reloading systemd and starting tsubasa-tun.service..."
  systemctl daemon-reload
  systemctl enable tsubasa-tun.service
  systemctl restart tsubasa-tun.service
  sleep 2
  if systemctl is-active --quiet tsubasa-tun.service; then
    log "Service tsubasa-tun.service is ACTIVE."
  else
    warn "Service failed to stay active. Recent logs:"
    journalctl -u tsubasa-tun.service -n 30 --no-pager || true
    exit 1
  fi
}

main() {
  if [[ "${1:-}" == "--uninstall" ]]; then
    uninstall_all
  fi
  require_root
  check_platform

  echo ""
  log "Configuring tsubasa-tun ${TSUBASA_TAG} server (matches BettboxCore-windows-amd64-tsubasa-v1.310.34.zip)"
  echo ""

  local default_pw
  default_pw="$(gen_password)"

  prompt_default PORT "UDP listen port or range (e.g. 15300 or 15300-15307)" "15300"
  prompt_default PASSWORD "Shared PSK password (leave default for random)" "$default_pw"
  prompt_default STREAMS "Enable streams mode for BettboxCore (true/false)" "true"
  prompt_default OBFS "Enable outer obfuscation (true/false; must match client)" "true"
  prompt_default OBFS_PREFIX "Obfs prefix (none|tls)" "none"
  prompt_default FEC "Enable FEC error correction (true/false; must match client)" "true"
  prompt_default HARQ "Enable FEC HARQ (true/false)" "true"
  prompt_default LOOK "Optional look mode (empty or quic; replaces obfs)" ""
  if [[ -n "$LOOK" ]]; then
    prompt_default LOOK_SITE "Server look-site host:port (optional)" ""
    prompt_default LOOK_NAME "Client look-name SNI for generated YAML" "example.com"
  fi
  prompt_default TRANSPORT "Transport (udp|faketcp|auto; recommend udp for BettboxCore)" "udp"
  prompt_default WITH_IPV6 "Carry IPv6 inside tunnel (true/false)" "false"
  prompt_default OPEN_UFW "Open UDP port in ufw if active (true/false)" "true"

  TUN_NAME="${TUN_NAME:-tsub0}"
  TUN_ADDR="${TUN_ADDR:-10.9.0.1/24}"
  TUN_MTU="${TUN_MTU:-1380}"
  MAX_WIRE="${MAX_WIRE:-1452}"
  WINDOW="${WINDOW:-auto}"
  POLICY="${POLICY:-auto}"
  GATEWAY="${GATEWAY:-true}"
  MULTI="${MULTI:-true}"
  CLIENT_TO_CLIENT="${CLIENT_TO_CLIENT:-false}"
  FEC_GEN="${FEC_GEN:-16}"
  FEC_MIN="${FEC_MIN:-0}"
  FEC_TARGET="${FEC_TARGET:-0.001}"
  CC="${CC:-false}"
  REORDER="${REORDER:-true}"
  IDLE="${IDLE:-2m}"
  TAIL_REPAIR="${TAIL_REPAIR:-true}"
  CONN_WINDOW="${CONN_WINDOW:-32M}"
  MAX_RATE="${MAX_RATE:-}"

  STREAMS="$(norm_bool "$STREAMS")"
  OBFS="$(norm_bool "$OBFS")"
  FEC="$(norm_bool "$FEC")"
  HARQ="$(norm_bool "$HARQ")"
  WITH_IPV6="$(norm_bool "$WITH_IPV6")"
  OPEN_UFW="$(norm_bool "$OPEN_UFW")"
  GATEWAY="$(norm_bool "$GATEWAY")"
  MULTI="$(norm_bool "$MULTI")"
  CLIENT_TO_CLIENT="$(norm_bool "$CLIENT_TO_CLIENT")"
  CC="$(norm_bool "$CC")"
  REORDER="$(norm_bool "$REORDER")"
  TAIL_REPAIR="$(norm_bool "$TAIL_REPAIR")"

  if [[ "$OBFS_PREFIX" != "none" && "$OBFS_PREFIX" != "tls" ]]; then
    die "Invalid OBFS_PREFIX '${OBFS_PREFIX}' (expected none or tls)."
  fi
  case "$TRANSPORT" in
    udp|faketcp|auto) ;;
    *) die "Invalid TRANSPORT '${TRANSPORT}' (expected udp, faketcp, or auto)." ;;
  esac
  if [[ -n "$LOOK" && "$LOOK" != "quic" ]]; then
    die "Invalid LOOK '${LOOK}' (expected empty or quic)."
  fi
  if [[ -n "$LOOK" && "$OBFS" == "true" ]]; then
    warn "look='${LOOK}' replaces obfs; disabling obfs automatically to satisfy tsubasa config validation."
    OBFS="false"
  fi
  if [[ "$MAX_WIRE" -lt 1200 || "$MAX_WIRE" -gt 65507 ]]; then
    die "Invalid MAX_WIRE '${MAX_WIRE}'."
  fi

  install_deps
  ensure_go
  build_tsubasa_tun
  write_configs
  maybe_open_ufw
  start_service

  echo ""
  echo "=================================================================="
  echo " tsubasa-tun ${TSUBASA_TAG} server installed and running!"
  echo " Config:      ${TOML_PATH}"
  echo " Env/Secret:  ${ENV_PATH}"
  echo " Service:     systemctl status tsubasa-tun"
  echo " Live logs:   journalctl -u tsubasa-tun -f"
  echo " Client YAML: ${CLIENT_YAML_PATH}"
  echo "=================================================================="
  echo ""
  cat "$CLIENT_YAML_PATH"
  echo ""
  echo "Remember: also open UDP port ${PORT} in your cloud provider security group / firewall."
  echo ""
}

main "$@"
