#!/usr/bin/env bash
# Native ObscuraSolverr installer; pinned release with SHA256 verification.
set -Eeuo pipefail
VERSION="v1.2.0"
DEFAULT_PORT="52783"
APP="obscura-solverr"
APP_USER="obscura-solverr"
APP_GROUP="obscura-solverr"
ETC="/etc/obscura-solverr"
STATE="/var/lib/obscura-solverr"
BIN="/usr/local/bin/obscura-solverr"
UNIT="/etc/systemd/system/obscura-solverr.service"
NGINX_CONF="/etc/nginx/conf.d/obscura-solverr.conf"
HTPASSWD="$ETC/htpasswd"
CONFIG="$ETC/config"
ENVFILE="$ETC/solverr.env"
MANAGER="/usr/local/sbin/obscura-solverr.sh"
INSTALLER="/usr/local/lib/obscura-solverr/install_obscura_api.sh"
REPO_BRANCH="feature/obscura-solverr"

log(){ echo "[obscura] $*"; }
die(){ echo "[obscura] ERROR: $*" >&2; exit 1; }
usage(){
  echo "Usage: sudo bash install_obscura_api.sh USER [PASSWORD] [PORT]"
  echo "Default shared high port: $DEFAULT_PORT (49152-65535). Omit PASSWORD for hidden interactive prompt."
}
urlencode(){ printf '%s' "$1" | python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read(), safe=""))'; }
get_public_ip(){ curl -4fsS --connect-timeout 3 --max-time 6 https://api.ipify.org 2>/dev/null | tr -d '[:space:]' || true; }
write_node_info(){
  local public_ip user_enc pass_enc api_url
  public_ip="$(get_public_ip)"
  [[ -n "$public_ip" ]] || public_ip="<PUBLIC_IP>"
  user_enc="$(urlencode "$USER_NAME")"
  pass_enc="$(urlencode "$PASSWORD")"
  api_url="http://${user_enc}:${pass_enc}@${public_ip}:${PORT}/v1"
  umask 077
  {
    printf 'API_URL=%s\n' "$api_url"
    printf 'HEALTH_URL=http://%s:%s/health\n' "$public_ip" "$PORT"
    printf 'USERNAME=%s\n' "$USER_NAME"
    printf 'PORT=%s\n' "$PORT"
  } > /root/obscura-solverr-node.txt
  chmod 0600 /root/obscura-solverr-node.txt
  echo
  echo "========== ObscuraSolverr 节点信息 =========="
  echo "API 地址（含账号密码）："
  echo "$api_url"
  echo
  echo "健康检查：http://${public_ip}:${PORT}/health"
  echo "节点信息已保存到：/root/obscura-solverr-node.txt（仅 root 可读）"
  echo
  echo "本机 API 自测（执行后按提示输入密码）："
  printf "curl -sS --max-time 90 -u '%s' -H 'Content-Type: application/json' -d '{\"cmd\":\"request.get\",\"url\":\"https://example.com\",\"maxTimeout\":30000}' 'http://127.0.0.1:%s/v1'\n" "$USER_NAME" "$PORT"
  echo
  echo "Cloudflare challenge self-test (recommended maxTimeout=180000ms; outer curl timeout=240s):"
  printf "curl -sS --max-time 240 -u '%s' -H 'Content-Type: application/json' -d '{\\"cmd\\":\\"request.get\\",\\"url\\":\\"https://nowsecure.nl\\",\\"maxTimeout\\":180000}' 'http://127.0.0.1:%s/v1'\\n" "$USER_NAME" "$PORT"
  echo
  if [[ "$public_ip" == "<PUBLIC_IP>" ]]; then
    log "Could not discover the public IPv4 address. Replace <PUBLIC_IP> with this VPS public IP."
  else
    log "Public API listens on 0.0.0.0:$PORT; allow TCP $PORT in the provider firewall/security group and host firewall."
  fi
  log "Warning: HTTP BasicAuth is not encrypted in transit. Prefer VPN/HTTPS or restrict source IPs."
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
[[ $(id -u) -eq 0 ]] || die "Run as root or with sudo."
command -v systemctl >/dev/null || die "systemd is required."
[[ $# -ge 1 && $# -le 3 ]] || { usage; exit 2; }

USER_NAME="$1"
PASSWORD="${2:-}"
PORT="${3:-$DEFAULT_PORT}"
[[ "$USER_NAME" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "Invalid username."
[[ "$PORT" =~ ^[0-9]{5}$ ]] && (( PORT >= 49152 && PORT <= 65535 )) || die "Port must be 49152-65535."
if [[ -z "$PASSWORD" ]]; then
  [[ -t 0 ]] || die "Non-interactive mode requires PASSWORD as arg 2."
  read -r -s -p "API password: " PASSWORD; echo
  read -r -s -p "Confirm password: " CONFIRM; echo
  [[ "$PASSWORD" == "$CONFIRM" && -n "$PASSWORD" ]] || die "Passwords differ or are empty."
fi
[[ ${#PASSWORD} -ge 12 ]] || log "Warning: password is shorter than 12 characters; use a stronger shared password."

if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y ca-certificates curl nginx apache2-utils iproute2 python3
elif command -v dnf >/dev/null; then
  dnf install -y ca-certificates curl nginx httpd-tools iproute python3
elif command -v yum >/dev/null; then
  yum install -y ca-certificates curl nginx httpd-tools iproute python3
elif command -v zypper >/dev/null; then
  zypper --non-interactive install ca-certificates curl nginx apache2-utils iproute2 python3
elif command -v pacman >/dev/null; then
  pacman -S --noconfirm --needed ca-certificates curl nginx apache iproute2 python
elif command -v apk >/dev/null; then
  apk add --no-cache ca-certificates curl nginx apache2-utils iproute2 python3
else
  die "Unsupported package manager."
fi
for c in nginx htpasswd ss curl sha256sum python3; do command -v "$c" >/dev/null || die "Missing dependency: $c"; done

if ss -ltnH | awk -v p=":$PORT" '$4 ~ (p "$") {f=1} END{exit !f}'; then
  [[ -f "$CONFIG" ]] && grep -q "^OBSCURA_PORT=$PORT$" "$CONFIG" || die "Port $PORT is in use; choose one other high port and use it on every VPS."
fi

case "$(uname -m)" in
  x86_64|amd64)
    ASSET="obscura-x86_64-linux-no-render-stealth.tar.gz"
    SHA="65542d2e57578e4b004ab7a009232fc243d3fb0074e7de2c7ec8f0e13d998f46" ;;
  aarch64|arm64)
    ASSET="obscura-aarch64-linux-no-render-stealth.tar.gz"
    SHA="3a18adffd0a6748a7db75041b3cb1b2f6e97437a25a108e266c85435830b72a9" ;;
  *) die "Unsupported architecture: $(uname -m)" ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
URL="https://github.com/Rhevin/obscura-solverr/releases/download/$VERSION/$ASSET"
log "Downloading $VERSION ($ASSET)"
curl -fL --retry 3 --connect-timeout 20 "$URL" -o "$TMP/$ASSET"
echo "$SHA  $TMP/$ASSET" | sha256sum -c -
mkdir "$TMP/unpack"
tar -xzf "$TMP/$ASSET" -C "$TMP/unpack"
FOUND="$(find "$TMP/unpack" -type f -name obscura -print -quit)"
[[ -n "$FOUND" ]] || die "Archive does not contain obscura binary."
install -m 0755 "$FOUND" "$BIN.new"
mv -f "$BIN.new" "$BIN"

getent group "$APP_GROUP" >/dev/null || groupadd --system "$APP_GROUP"
id "$APP_USER" >/dev/null 2>&1 || useradd --system --gid "$APP_GROUP" --home-dir "$STATE" --create-home --shell /usr/sbin/nologin "$APP_USER"
install -d -o "$APP_USER" -g "$APP_GROUP" -m 0750 "$STATE"
install -d -m 0750 "$ETC"
printf 'OBSCURA_USER=%s\nOBSCURA_PORT=%s\nOBSCURA_VERSION=%s\n' "$USER_NAME" "$PORT" "$VERSION" > "$CONFIG"
chmod 0600 "$CONFIG"

cat > "$ENVFILE" <<'EOF'
OBSCURA_SOLVERR_INITIAL_SCRIPT_MS=45000
OBSCURA_SCRIPT_DEADLINE_MS=120000
OBSCURA_NAV_TIMEOUT_MS=130000
OBSCURA_FETCH_TIMEOUT_MS=120000
RUST_LOG=obscura=info,obscura_solverr=info
EOF
chmod 0640 "$ENVFILE"
chown root:"$APP_GROUP" "$ENVFILE"
printf '%s\n' "$PASSWORD" | htpasswd -B -i -c "$HTPASSWD" "$USER_NAME" >/dev/null

NGINX_USER="$(nginx -T 2>/dev/null | awk '$1=="user"{gsub(/;/,"",$2);print $2;exit}')"
if [[ -z "$NGINX_USER" ]]; then
  NGINX_USER="$(ps -eo user=,comm= | awk '$2=="nginx" && $1!="root"{print $1;exit}')"
fi
if [[ -n "$NGINX_USER" ]] && id "$NGINX_USER" >/dev/null 2>&1; then
  NGINX_GROUP="$(id -gn "$NGINX_USER")"
  chown root:"$NGINX_GROUP" "$ETC" "$HTPASSWD"
  chmod 0750 "$ETC"
  chmod 0640 "$HTPASSWD"
else
  chmod 0755 "$ETC"
  chmod 0644 "$HTPASSWD"
fi

cat > "$UNIT" <<EOF
[Unit]
Description=ObscuraSolverr FlareSolverr-compatible API
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
User=$APP_USER
Group=$APP_GROUP
WorkingDirectory=$STATE
Environment=HOME=$STATE
EnvironmentFile=-$ENVFILE
ExecStart=$BIN solverr --stealth --host 127.0.0.1 --port 8191
Restart=on-failure
RestartSec=5
TimeoutStopSec=30
LimitNOFILE=65535
TasksMax=128
CPUQuota=100%
MemoryHigh=640M
MemoryMax=768M
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
[Install]
WantedBy=multi-user.target
EOF

cat > "$NGINX_CONF" <<EOF
server {
 listen 0.0.0.0:$PORT;
 server_name _;
 access_log /var/log/nginx/obscura-solverr-access.log;
 error_log /var/log/nginx/obscura-solverr-error.log warn;
 client_max_body_size 16m;
 location / {
  auth_basic "ObscuraSolverr API";
  auth_basic_user_file $HTPASSWD;
  proxy_pass http://127.0.0.1:8191;
  proxy_http_version 1.1;
  proxy_set_header Host \$host;
  proxy_set_header X-Real-IP \$remote_addr;
  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
  proxy_set_header X-Forwarded-Proto \$scheme;
  proxy_connect_timeout 10s;
  proxy_send_timeout 310s;
  proxy_read_timeout 310s;
  proxy_buffering off;
 }
}
EOF

nginx -t
systemctl daemon-reload
systemctl enable --now "$APP"
systemctl enable --now nginx
systemctl reload nginx || systemctl restart nginx

install -d -m 0755 "$(dirname "$INSTALLER")"
install -m 0755 "$0" "$INSTALLER"
curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/$REPO_BRANCH/manage_obscura_api.sh" -o "$MANAGER"
chmod 0755 "$MANAGER"
ln -sfn "$MANAGER" /usr/local/sbin/obscura-solverr-manage
ln -sfn "$MANAGER" /usr/local/bin/obscura-solverr.sh

# Wait for the internal service before checking the authenticated public entry.
READY=0
for _ in $(seq 1 30); do
  if curl -fsS --max-time 3 http://127.0.0.1:8191/health >/dev/null 2>&1; then READY=1; break; fi
  sleep 1
done
[[ "$READY" == 1 ]] || die "ObscuraSolverr internal health check failed. Inspect: journalctl -u $APP -n 100 --no-pager"

CODE=""
for _ in $(seq 1 15); do
  CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$PORT/health" || true)"
  [[ "$CODE" == 401 ]] && break
  sleep 1
done
[[ "$CODE" == 401 ]] || die "Unauthenticated health check expected 401, got ${CODE:-no response}."
CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 -u "$USER_NAME:$PASSWORD" "http://127.0.0.1:$PORT/health" || true)"
[[ "$CODE" == 200 ]] || die "Authenticated health check failed: HTTP ${CODE:-no response}."

write_node_info
log "Installed $VERSION. Management: sudo obscura-solverr.sh help"
log "External access requires TCP $PORT to be allowed in both the VPS firewall and provider security group."
log "HTTP BasicAuth is not encrypted in transit; use VPN/HTTPS or restrict source IPs."
