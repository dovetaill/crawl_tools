#!/usr/bin/env bash
# Native FlareSolverr-Go installer for Debian 12/13 and Ubuntu 22.04/24.04.
set -Eeuo pipefail

# Our release: upstream v0.11.1 + patches/flaresolverr-go/v0.11.1-p1.patch, built by build_flaresolverr_go.sh.
# Keep version and checksums identical to manage_flaresolverr_go.sh (checked by the tests).
FS_RELEASE="v0.11.1-p1"
DEFAULT_USER="niuniu"
DEFAULT_PORT="52783"
BRANCH="master"
APP="flaresolverr-go"
APP_USER="flaresolverr-go"
APP_GROUP="flaresolverr-go"
ETC="/etc/flaresolverr-go"
CONFIG="$ETC/node.conf"
ENVFILE="$ETC/flaresolverr.env"
HTPASSWD="$ETC/htpasswd"
STATE="/var/lib/flaresolverr-go"
BIN="/usr/local/bin/flaresolverr-go"
WRAPPER="/usr/local/libexec/flaresolverr-go-wrapper"
UNIT="/etc/systemd/system/flaresolverr-go.service"
WATCHDOG="/usr/local/libexec/flaresolverr-go-watchdog"
WATCHDOG_SERVICE="/etc/systemd/system/flaresolverr-go-watchdog.service"
WATCHDOG_TIMER="/etc/systemd/system/flaresolverr-go-watchdog.timer"
CTL="/usr/local/libexec/flaresolverr-go-ctl"
CTL_SERVICE="/etc/systemd/system/flaresolverr-go-ctl.service"
CTL_PENDING="/run/flaresolverr-go-ctl.pending"
NGINX_CONF="/etc/nginx/conf.d/flaresolverr-go.conf"
INSTALLER="/usr/local/lib/flaresolverr-go/install_flaresolverr_go.sh"
MANAGER="/usr/local/sbin/flaresolverr-go.sh"
NODE_FILE="/root/flaresolverr-go-node.txt"

SHA_AMD64="a8babcd0d9d7f4122032935633089fb679c8ebecf632c72924ff4968636952e3"
SHA_ARM64="519438613b627bb278f3bb7e18373509116f2fa86c528cb3fbeeed056ee5a296"
RELEASE_URL="https://github.com/dovetaill/crawl_tools/releases/download/flaresolverr-go-$FS_RELEASE"

log(){ echo "[flaresolverr-go] $*"; }
die(){ echo "[flaresolverr-go] ERROR: $*" >&2; exit 1; }
usage(){
  cat <<EOF
Usage: sudo bash install_flaresolverr_go.sh [USERNAME] [PUBLIC_PORT]

Defaults:
  USERNAME    $DEFAULT_USER
  PUBLIC_PORT $DEFAULT_PORT

The API password is entered interactively (hidden), never passed on the command line.
Public port must be in 49152-65535. Internal API remains on 127.0.0.1:8191.
EOF
}
valid_port(){
  [[ ${1:-} =~ ^[0-9]{5}$ ]] && (( 10#${1} >= 49152 && 10#${1} <= 65535 ))
}
compute_tuning(){
  local mem_mb cpu_cores reserve headroom
  mem_mb="$(awk '/^MemTotal:/{print int($2/1024); exit}' "${FS_PROC_MEMINFO:-/proc/meminfo}")" || die "Cannot read total memory."
  [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb > 0 )) || die "Invalid total memory (MiB): $mem_mb"
  cpu_cores="${FS_NPROC:-$(nproc)}" || die "Cannot read CPU count."
  [[ "$cpu_cores" =~ ^[0-9]+$ ]] && (( cpu_cores > 0 )) || die "Invalid CPU count: $cpu_cores"

  if (( mem_mb < 1500 )); then
    reserve=110
    headroom=100
  else
    reserve=400
    headroom=350
  fi
  if [[ -n "${FS_POOL_SIZE:-}" ]]; then
    [[ "$FS_POOL_SIZE" =~ ^[0-9]+$ ]] && (( 10#$FS_POOL_SIZE >= 1 && 10#$FS_POOL_SIZE <= 16 )) || die "Invalid pool size (1-16): $FS_POOL_SIZE"
    FS_TUNE_POOL=$(( 10#$FS_POOL_SIZE ))
  else
    FS_TUNE_POOL=$(( (mem_mb - reserve) / 1200 ))
    (( FS_TUNE_POOL > cpu_cores )) && FS_TUNE_POOL=$cpu_cores
    (( FS_TUNE_POOL < 1 )) && FS_TUNE_POOL=1
    (( FS_TUNE_POOL > 16 )) && FS_TUNE_POOL=16
  fi
  FS_TUNE_MEMMAX_MB=$(( (mem_mb - reserve) / 50 * 50 ))
  (( FS_TUNE_MEMMAX_MB < 750 )) && FS_TUNE_MEMMAX_MB=750
  FS_TUNE_MAXMEM_MB=$(( FS_TUNE_MEMMAX_MB - headroom ))
  (( FS_TUNE_MAXMEM_MB < 650 )) && FS_TUNE_MAXMEM_MB=650
  (( FS_TUNE_MAXMEM_MB > 16384 )) && FS_TUNE_MAXMEM_MB=16384
  FS_TUNE_TASKS_MAX=$(( 512 * (FS_TUNE_POOL + 1) ))
}
get_public_ip(){
  curl -4fsS --connect-timeout 3 --max-time 8 https://api.ipify.org 2>/dev/null | tr -d '[:space:]' || true
}
urlencode_stdin(){
  python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read(), safe=""))'
}
netrc_quote(){
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\\"/\\\\\\"}"
  printf '"%s"' "$value"
}
make_netrc(){
  local file="$1" user="$2" pass="$3"
  umask 077
  printf 'machine 127.0.0.1 login %s password %s\n' \
    "$(netrc_quote "$user")" "$(netrc_quote "$pass")" > "$file"
  chmod 0600 "$file"
}
nginx_worker(){
  local u
  u="$(nginx -T 2>/dev/null | awk '$1=="user"{gsub(/;/,"",$2);print $2;exit}')"
  if [[ -z "$u" ]]; then
    u="$(ps -eo user=,comm= | awk '$2=="nginx" && $1!="root"{print $1;exit}')"
  fi
  echo "${u:-www-data}"
}
secure_auth_files(){
  local u g
  u="$(nginx_worker)"
  id "$u" >/dev/null 2>&1 || die "Cannot identify Nginx worker user: $u"
  g="$(id -gn "$u")"
  chown root:"$g" "$ETC" "$HTPASSWD"
  chmod 0750 "$ETC"
  chmod 0640 "$HTPASSWD"
}
print_node_info(){
  local public_ip pass_encoded api_url
  public_ip="$(get_public_ip)"
  [[ -n "$public_ip" ]] || public_ip="<PUBLIC_IP>"
  pass_encoded="$(printf '%s' "$PASSWORD" | urlencode_stdin)"
  api_url="http://$USERNAME:$pass_encoded@$public_ip:$PORT/v1"
  umask 077
  {
    printf 'API_URL=%s\n' "$api_url"
    printf 'HEALTH_URL=http://%s:%s/health\n' "$public_ip" "$PORT"
    printf 'USERNAME=%s\nPORT=%s\n' "$USERNAME" "$PORT"
  } > "$NODE_FILE"
  chmod 0600 "$NODE_FILE"

  echo
  echo "========== FlareSolverr-Go 节点信息 =========="
  echo "FlareSolverr API 地址（含账号密码）："
  echo "$api_url"
  echo
  echo "健康检查：http://$public_ip:$PORT/health"
  echo "节点信息已保存：$NODE_FILE（仅 root 可读）"
  echo
  echo "认证健康检查（会提示输入密码，预期 HTTP 200）："
  printf "curl -i -u '%s' 'http://127.0.0.1:%s/health'\n" "$USERNAME" "$PORT"
  echo
  echo "普通 API 自测："
  printf "curl -sS --max-time 90 -u '%s' -H 'Content-Type: application/json' -d '{\"cmd\":\"request.get\",\"url\":\"https://example.com\",\"maxTimeout\":30000}' 'http://127.0.0.1:%s/v1'\n" "$USERNAME" "$PORT"
  echo
  echo "Cloudflare 目标站自测（按需执行，客户端等待 240 秒）："
  printf "sudo flaresolverr-go.sh test-target 'https://czbooks.net/n/s6kfa8/s6og98fd?chapterNumber=12' 120000\n"
  echo
  log "Nginx binds 0.0.0.0:$PORT. Allow TCP $PORT in the host firewall and VPS provider security group."
  log "Internal FlareSolverr-Go API stays on 127.0.0.1:8191."
  log "HTTP BasicAuth does not encrypt traffic; use HTTPS/VPN or restrict source IPs."
}

if [[ ${1:-} == "--help" || ${1:-} == "-h" ]]; then usage; exit 0; fi
[[ $(id -u) -eq 0 ]] || die "Run as root or with sudo."
[[ $# -le 2 ]] || { usage; exit 2; }

USERNAME="${1:-$DEFAULT_USER}"
PORT="${2:-$DEFAULT_PORT}"
[[ "$USERNAME" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "Username may contain only letters, digits, dot, underscore and hyphen."
valid_port "$PORT" || die "Public port must be between 49152 and 65535."

if [[ ! -r /etc/os-release ]]; then die "Cannot identify Linux distribution."; fi
. /etc/os-release
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64)
    ASSET="flaresolverr-go_${FS_RELEASE#v}_linux_amd64"
    SHA="$SHA_AMD64"
    ;;
  aarch64|arm64)
    ASSET="flaresolverr-go_${FS_RELEASE#v}_linux_arm64"
    SHA="$SHA_ARM64"
    ;;
  *)
    die "Unsupported CPU architecture: $ARCH (supported: x86_64, aarch64)."
    ;;
esac

if [[ "$ID" == "debian" ]]; then
  [[ "$VERSION_ID" == "12" || "$VERSION_ID" == "13" ]] || die "Supported Debian releases are 12 and 13."
elif [[ "$ID" == "ubuntu" ]]; then
  [[ "$VERSION_ID" == "22.04" || "$VERSION_ID" == "24.04" ]] || die "Supported Ubuntu releases are 22.04 and 24.04."
else
  die "This installer currently supports Debian 12/13 and Ubuntu 22.04/24.04."
fi

compute_tuning
read -r -s -p "API password for user '$USERNAME': " PASSWORD; echo
read -r -s -p "Confirm API password: " PASSWORD_CONFIRM; echo
[[ -n "$PASSWORD" && "$PASSWORD" == "$PASSWORD_CONFIRM" ]] || die "Password is empty or the confirmation does not match."
(( ${#PASSWORD} >= 12 )) || die "Use an API password of at least 12 characters."

export DEBIAN_FRONTEND=noninteractive
apt-get update
if [[ "$ID" == "debian" ]]; then
  apt-get install -y ca-certificates curl nginx apache2-utils python3 chromium xvfb xauth iproute2
  if [[ -x /usr/lib/chromium/chromium ]]; then
    BROWSER_BIN="/usr/lib/chromium/chromium"
  else
    BROWSER_BIN="$(command -v chromium || true)"
  fi
else
  if [[ "$ARCH" != "x86_64" && "$ARCH" != "amd64" ]]; then
    die "Ubuntu ARM64 browser packaging is not validated by this installer; use Debian 12/13 ARM64."
  fi
  apt-get install -y ca-certificates curl nginx apache2-utils python3 xvfb xauth iproute2 gnupg
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://dl.google.com/linux/linux_signing_key.pub | gpg --dearmor --yes -o /etc/apt/keyrings/google-chrome.gpg
  chmod 0644 /etc/apt/keyrings/google-chrome.gpg
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" > /etc/apt/sources.list.d/google-chrome.list
  apt-get update
  apt-get install -y google-chrome-stable
  if [[ -x /opt/google/chrome/chrome ]]; then
    BROWSER_BIN="/opt/google/chrome/chrome"
  else
    BROWSER_BIN="$(command -v google-chrome-stable || true)"
  fi
fi
[[ -n "$BROWSER_BIN" && -x "$BROWSER_BIN" ]] || die "Chromium/Chrome executable was not found after package installation."
for cmd in curl nginx htpasswd Xvfb xauth ss sha256sum python3; do
  command -v "$cmd" >/dev/null 2>&1 || die "Required command not found: $cmd"
done

if ss -ltnH | awk -v p=":$PORT" '$4 ~ (p "$") {found=1} END{exit !found}'; then
  die "TCP port $PORT is already in use. Choose another high port."
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
log "Downloading $FS_RELEASE ($ASSET)"
curl -fL --retry 3 --connect-timeout 20 "$RELEASE_URL/$ASSET" -o "$TMP/$ASSET"
echo "$SHA  $TMP/$ASSET" | sha256sum -c -
install -m 0755 "$TMP/$ASSET" "$BIN.new"
mv -f "$BIN.new" "$BIN"

getent group "$APP_GROUP" >/dev/null || groupadd --system "$APP_GROUP"
id "$APP_USER" >/dev/null 2>&1 || useradd --system --gid "$APP_GROUP" --home-dir "$STATE" --create-home --shell /usr/sbin/nologin "$APP_USER"
install -d -o "$APP_USER" -g "$APP_GROUP" -m 0750 "$STATE" "$STATE/.cache"
install -d -m 0750 "$ETC"
install -d -m 0755 /usr/local/libexec /usr/local/lib/flaresolverr-go

cat > "$CONFIG" <<EOF
FS_USER=$USERNAME
FS_PORT=$PORT
FS_VERSION=$FS_RELEASE
EOF
chmod 0600 "$CONFIG"

cat > "$ENVFILE" <<EOF
HOST=127.0.0.1
PORT=8191
HEADLESS=true
EGRESS_GUARD=true
ALLOW_LOCAL_PROXIES=true
PROXY_URL=socks5://127.0.0.1:18190
BROWSER_PATH=$BROWSER_BIN
BROWSER_SANDBOX=false
BROWSER_POOL_SIZE=$FS_TUNE_POOL
BROWSER_POOL_TIMEOUT=45s
MAX_MEMORY_MB=$FS_TUNE_MAXMEM_MB
SESSION_TTL=25m
SESSION_CLEANUP_INTERVAL=1m
MAX_SESSIONS=$FS_TUNE_POOL
CLEARANCE_CACHE_ENABLED=true
CLEARANCE_TTL=25m
DEFAULT_TIMEOUT=60s
MAX_TIMEOUT=90s
PROXY_STRATEGY=sticky-domain
LOG_LEVEL=info
LOG_HTML=false
DASHBOARD_ENABLED=false
TRUST_PROXY=true
TRUSTED_PROXIES=127.0.0.1/32
RATE_LIMIT_ENABLED=false
RATE_LIMIT_RPM=300
EOF
chmod 0640 "$ENVFILE"
chown root:"$APP_GROUP" "$ENVFILE"

printf '%s\n' "$PASSWORD" | htpasswd -B -i -c "$HTPASSWD" "$USERNAME" >/dev/null
secure_auth_files

cat > "$WRAPPER" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
DISPLAY_NUM=99
export DISPLAY=":$DISPLAY_NUM"
X_SOCKET="/tmp/.X11-unix/X99"
X_LOCK="/tmp/.X99-lock"
APP_BIN="/usr/local/bin/flaresolverr-go"
mkdir -p /tmp/.X11-unix
chmod 1777 /tmp/.X11-unix
rm -f "$X_LOCK" "$X_SOCKET"

/usr/bin/Xvfb ":$DISPLAY_NUM" -screen 0 1920x1080x24 -ac -nolisten tcp &
XVFB_PID=$!
APP_PID=""

cleanup(){
  set +e
  if [[ -n "$APP_PID" ]]; then kill -TERM "$APP_PID" 2>/dev/null; fi
  kill -TERM "$XVFB_PID" 2>/dev/null
  [[ -n "$APP_PID" ]] && wait "$APP_PID" 2>/dev/null
  wait "$XVFB_PID" 2>/dev/null
}
trap cleanup EXIT
trap 'exit 143' TERM INT

ready=0
for _ in $(seq 1 150); do
  if [[ -S "$X_SOCKET" ]]; then ready=1; break; fi
  kill -0 "$XVFB_PID" 2>/dev/null || { echo "Xvfb exited before becoming ready" >&2; exit 1; }
  sleep 0.1
done
[[ "$ready" == 1 ]] || { echo "Xvfb startup timed out" >&2; exit 1; }

"$APP_BIN" &
APP_PID=$!
while kill -0 "$APP_PID" 2>/dev/null; do
  if ! kill -0 "$XVFB_PID" 2>/dev/null; then
    echo "Xvfb exited unexpectedly; stopping FlareSolverr-Go" >&2
    kill -TERM "$APP_PID" 2>/dev/null || true
    set +e; wait "$APP_PID"; rc=$?; set -e
    exit 1
  fi
  sleep 1
done
set +e
wait "$APP_PID"
rc=$?
set -e
exit "$rc"
EOF
chmod 0755 "$WRAPPER"

cat > "$UNIT" <<EOF
[Unit]
Description=FlareSolverr-Go API service
After=network-online.target nginx.service
Wants=network-online.target
[Service]
Type=simple
User=$APP_USER
Group=$APP_GROUP
WorkingDirectory=$STATE
Environment=HOME=$STATE
Environment=XDG_CACHE_HOME=$STATE/.cache
EnvironmentFile=$ENVFILE
ExecStart=$WRAPPER
Restart=on-failure
RestartSec=5
TimeoutStartSec=240
TimeoutStopSec=45
KillMode=mixed
LimitNOFILE=65535
TasksMax=$FS_TUNE_TASKS_MAX
MemoryMax=${FS_TUNE_MEMMAX_MB}M
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=$STATE /tmp
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
LockPersonality=true
RestrictSUIDSGID=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
[Install]
WantedBy=multi-user.target
EOF

cat > "$WATCHDOG" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
STATE_FILE="${FS_WATCHDOG_STATE:-/run/flaresolverr-go-watchdog.state}"
STUCK_SECS=240

systemctl is-active --quiet flaresolverr-go || { rm -f "$STATE_FILE"; exit 0; }

if health="$(curl -fsS --max-time 5 http://127.0.0.1:8191/health)"; then
  sig="$(python3 -c '
import json, sys
try:
    pool = json.load(sys.stdin)["pool"]
    print("ok" if int(pool.get("available", 0)) > 0 else "busy:%s/%s" % (pool.get("acquired"), pool.get("released")))
except (ValueError, KeyError, TypeError, AttributeError):
    print("bad")
' <<<"$health")"
else
  sig="down"
fi

if [[ "$sig" == "ok" ]]; then
  rm -f "$STATE_FILE"
  exit 0
fi

now="$(date +%s)"
prev_sig="" first_ts=""
[[ -r "$STATE_FILE" ]] && read -r prev_sig first_ts < "$STATE_FILE"
if [[ "$prev_sig" != "$sig" || ! "$first_ts" =~ ^[0-9]+$ ]]; then
  printf '%s %s\n' "$sig" "$now" > "$STATE_FILE"
  exit 0
fi
(( now - first_ts < STUCK_SECS )) && exit 0

echo "[flaresolverr-go-watchdog] stuck ($sig) for $((now - first_ts))s; sending SIGQUIT for goroutine dump and restart" >&2
rm -f "$STATE_FILE"
pkill -QUIT -u flaresolverr-go -f '^/usr/local/bin/flaresolverr-go$' || systemctl restart flaresolverr-go
EOF
chmod 0755 "$WATCHDOG"

cat > "$WATCHDOG_SERVICE" <<'EOF'
[Unit]
Description=FlareSolverr-Go browser pool watchdog
After=flaresolverr-go.service
[Service]
Type=oneshot
ExecStart=/usr/local/libexec/flaresolverr-go-watchdog
EOF

cat > "$WATCHDOG_TIMER" <<'EOF'
[Unit]
Description=Run FlareSolverr-Go browser pool watchdog
[Timer]
OnBootSec=2min
OnUnitActiveSec=60s
AccuracySec=5s
[Install]
WantedBy=timers.target
EOF

cat > "$CTL" <<'EOF'
#!/usr/bin/env python3
import errno
import ipaddress
import json
import os
import socket
import subprocess
import threading
import time
import urllib.parse
import urllib.request
import uuid
from contextlib import suppress
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HEALTH_URL = os.environ.get("FS_INTERNAL_HEALTH_URL", "http://127.0.0.1:8191/health")
METER_EPOCH = str(uuid.uuid4())
ROUTES = {"/status": "GET", "/relay": "POST", "/restart": "POST", "/update": "POST"}
ACTION_LOCK = threading.Lock()
DIRECT_LOCK = threading.Lock()
DIRECT_TX_BYTES = 0
DIRECT_RX_BYTES = 0
DIRECT_PORT = 0


def proxy_loopback_ip(proxy_id: int) -> str:
    if not isinstance(proxy_id, int) or isinstance(proxy_id, bool) or not 1 <= proxy_id <= 2097151:
        raise ValueError("proxy_id must be an integer between 1 and 2097151")
    b1 = ((proxy_id >> 14) & 127) + 1
    b2 = ((proxy_id >> 7) & 127) + 1
    b3 = (proxy_id & 127) + 1
    return f"127.{b1}.{b2}.{b3}"


def parse_upstream_endpoint(raw: str) -> tuple[str, str, int]:
    if not isinstance(raw, str):
        raise ValueError("endpoint must be a string")
    u = urllib.parse.urlsplit(raw)
    host, port = u.hostname, u.port
    if (u.scheme not in ("http", "socks5") or u.username is not None or u.password is not None
            or u.path not in ("", "/") or u.query or u.fragment or not host or port is None or not 1 <= port <= 65535):
        raise ValueError("endpoint must be http://host:port or socks5://host:port")
    return u.scheme, host, port


def dial_validated_upstream(host: str, port: int) -> socket.socket:
    deadline = time.monotonic() + 12.0
    infos = socket.getaddrinfo(host, port, socket.AF_UNSPEC, socket.SOCK_STREAM)
    if not infos:
        raise OSError("upstream DNS resolution returned no addresses")
    test_allow = os.environ.get("FS_TEST_UPSTREAM", "")
    for _, _, _, _, sockaddr in infos:
        ip = ipaddress.ip_address(sockaddr[0])
        effective_ip = (ip.ipv4_mapped or ip) if ip.version == 6 else ip
        if f"{effective_ip}:{port}" != test_allow and not effective_ip.is_global:
            raise PermissionError(f"non-global upstream address blocked: {sockaddr[0]}")

    infos.sort(key=lambda info: info[0] != socket.AF_INET)
    candidates = infos[:4]
    last_error = None
    for idx, (family, socktype, proto, _, sockaddr) in enumerate(candidates):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise last_error or TimeoutError("upstream dial timed out")
        attempts_left = len(candidates) - idx
        timeout = min(remaining, max(2.5, remaining / attempts_left))
        sock = None
        try:
            sock = socket.socket(family, socktype, proto)
            sock.settimeout(timeout)
            sock.connect(sockaddr)
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
            if hasattr(socket, "TCP_KEEPIDLE"):
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 60)
            if hasattr(socket, "TCP_KEEPINTVL"):
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 15)
            if hasattr(socket, "TCP_KEEPCNT"):
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 4)
            sock.settimeout(None)
            return sock
        except OSError as exc:
            if sock is not None:
                sock.close()
            last_error = exc
    raise last_error


def incoming_clients(listener):
    with listener:
        while True:
            try:
                client, _ = listener.accept()
            except OSError as exc:
                if exc.errno == errno.EBADF:
                    return
                if exc.errno in (errno.EMFILE, errno.ENFILE):
                    time.sleep(0.05)
                continue
            yield client


def pump_streams(client, upstream, relay=None):
    lock = DIRECT_LOCK if relay is None else relay.lock

    def pump(src, dst):
        global DIRECT_TX_BYTES, DIRECT_RX_BYTES
        try:
            while chunk := src.recv(32768):
                dst.sendall(chunk)
                with lock:
                    if relay is None:
                        if src is client:
                            DIRECT_TX_BYTES += len(chunk)
                        else:
                            DIRECT_RX_BYTES += len(chunk)
                    elif src is client:
                        relay.tx_bytes += len(chunk)
                    else:
                        relay.rx_bytes += len(chunk)
        except OSError:
            # Wake the other pump even if it is blocked in recv().
            for sock in (src, dst):
                with suppress(OSError):
                    sock.shutdown(socket.SHUT_RDWR)
        else:
            with suppress(OSError):
                dst.shutdown(socket.SHUT_WR)

    client.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    reply = threading.Thread(target=pump, args=(upstream, client), daemon=True)
    try:
        reply.start()
    except RuntimeError:
        for sock in (client, upstream):
            with suppress(OSError):
                sock.shutdown(socket.SHUT_RDWR)
        return
    pump(client, upstream)
    reply.join(30)
    if reply.is_alive():
        for sock in (client, upstream):
            with suppress(OSError):
                sock.shutdown(socket.SHUT_RDWR)
        reply.join()


@dataclass
class RelayEntry:
    proxy_id: int
    subscription_id: int | None
    scheme: str
    host: str
    port: int
    bind_ip: str
    bind_port: int
    tx_bytes: int = 0
    rx_bytes: int = 0
    lock: threading.Lock = field(default_factory=threading.Lock)

    def accept_clients(self, listener):
        for client in incoming_clients(listener):
            with self.lock:
                host, port = self.host, self.port
            try:
                threading.Thread(target=self.forward, args=(client, host, port), daemon=True).start()
            except RuntimeError:
                client.close()
                time.sleep(0.05)

    def forward(self, client, host, port):
        try:
            upstream = dial_validated_upstream(host, port)
        except (OSError, ValueError):
            client.close()
            return

        with client, upstream:
            pump_streams(client, upstream, self)


RELAY_LOCK = threading.Lock()
RELAYS: dict[int, RelayEntry] = {}


def ensure_relay(proxy_id, subscription_id, scheme, host, port, bind_ip):
    with RELAY_LOCK:
        entry = RELAYS.get(proxy_id)
        if entry is not None:
            with entry.lock:
                entry.subscription_id = subscription_id
                entry.scheme, entry.host, entry.port = scheme, host, port
            return entry

        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind((bind_ip, int(os.environ.get("FS_RELAY_PORT", "18191"))))
            listener.listen(128)
            entry = RelayEntry(proxy_id, subscription_id, scheme, host, port, bind_ip, listener.getsockname()[1])
            RELAYS[proxy_id] = entry
            threading.Thread(target=entry.accept_clients, args=(listener,), daemon=True).start()
        except Exception:
            listener.close()
            RELAYS.pop(proxy_id, None)
            raise
        return entry


def recv_exact(sock, n):
    data = bytearray()
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError
        data.extend(chunk)
    return bytes(data)


def handle_direct(client):
    def reply(code):
        client.sendall(bytes((5, code, 0, 1)) + b"\0" * 6)

    with client:
        client.settimeout(5.0)
        try:
            ver, nmethods = recv_exact(client, 2)
            if ver != 5 or nmethods == 0:
                return
            methods = recv_exact(client, nmethods)
            if 0x00 not in methods:
                client.sendall(b"\x05\xff")
                return
            client.sendall(b"\x05\x00")

            ver, cmd, _rsv, atyp = recv_exact(client, 4)
            if ver != 5:
                return
            if cmd != 0x01:
                return reply(0x07)
            if atyp == 0x01:
                host = socket.inet_ntop(socket.AF_INET, recv_exact(client, 4))
            elif atyp == 0x03:
                dlen = recv_exact(client, 1)[0]
                if dlen == 0:
                    return
                host = recv_exact(client, dlen).decode("ascii")
            elif atyp == 0x04:
                host = socket.inet_ntop(socket.AF_INET6, recv_exact(client, 16))
            else:
                return reply(0x08)
            port = int.from_bytes(recv_exact(client, 2), "big")
            if port == 0:
                return reply(0x01)

            try:
                upstream = dial_validated_upstream(host, port)
            except PermissionError:
                return reply(0x02)
            except socket.gaierror:
                return reply(0x04)
            except (OSError, ValueError):
                return reply(0x05)
            with upstream:
                reply(0x00)
                client.settimeout(None)
                pump_streams(client, upstream)
        except (EOFError, UnicodeDecodeError, OSError):
            return


def accept_direct_clients(listener):
    for client in incoming_clients(listener):
        try:
            threading.Thread(target=handle_direct, args=(client,), daemon=True).start()
        except RuntimeError:
            client.close()
            time.sleep(0.05)


def systemctl(*args):
    out = subprocess.run(["systemctl", *args], capture_output=True, text=True, timeout=10).stdout.strip()
    return out or "unknown"


def fetch_health():
    with urllib.request.urlopen(HEALTH_URL, timeout=4) as resp:
        return resp.status, json.load(resp)


def collect_status():
    kb = dict.fromkeys(("MemTotal", "MemAvailable", "SwapTotal", "SwapFree"), 0)
    with open(os.environ.get("FS_PROC_MEMINFO", "/proc/meminfo"), encoding="utf-8") as f:
        for line in f:
            key, _, rest = line.partition(":")
            if key in kb:
                kb[key] = int(rest.split()[0])
    with open(os.environ.get("FS_PROC_LOADAVG", "/proc/loadavg"), encoding="utf-8") as f:
        load_1m = round(float(f.read().split()[0]), 2)
    conf_version = ""
    conf = os.environ.get("FS_NODE_CONF", "/etc/flaresolverr-go/node.conf")
    if os.access(conf, os.R_OK):
        with open(conf, encoding="utf-8") as f:
            for line in f:
                if line.startswith("FS_VERSION="):
                    conf_version = line.split("=", 1)[1].strip()
    service_state = systemctl("is-active", "flaresolverr-go")
    watchdog_state = systemctl("is-active", "flaresolverr-go-watchdog.timer")
    uptime_secs = 0
    if service_state == "active":
        ts = systemctl("show", "-p", "ActiveEnterTimestampMonotonic", "--value", "flaresolverr-go")
        if ts.isdigit() and int(ts) > 0:
            uptime_secs = max(0, (time.monotonic_ns() // 1000 - int(ts)) // 1_000_000)
    version, pool = conf_version, None
    try:
        _, d = fetch_health()
        if isinstance(d, dict):
            raw_ver = str(d.get("version") or "")
            version = ("v" + raw_ver if raw_ver and not raw_ver.startswith("v") else raw_ver) or conf_version
            p = d.get("pool")
            if isinstance(p, dict):
                pool = {k: int(p.get(k, 0)) for k in ("size", "available", "acquired", "released", "recycled", "errors")}
    except (OSError, ValueError, KeyError, TypeError):
        pool = None
        version = conf_version
    with RELAY_LOCK:
        entries = sorted(RELAYS.values(), key=lambda e: e.proxy_id)
    proxy_traffic = []
    for entry in entries:
        with entry.lock:
            proxy_traffic.append({
                "proxy_id": entry.proxy_id, "subscription_id": entry.subscription_id,
                "tx_bytes": entry.tx_bytes, "rx_bytes": entry.rx_bytes,
            })
    status = {
        "ok": True,
        "version": version,
        "service_state": service_state,
        "watchdog_state": watchdog_state,
        "uptime_secs": uptime_secs,
        "load_1m": load_1m,
        "mem_total_mb": kb["MemTotal"] // 1024,
        "mem_avail_mb": kb["MemAvailable"] // 1024,
        "swap_total_mb": kb["SwapTotal"] // 1024,
        "swap_used_mb": max(0, (kb["SwapTotal"] - kb["SwapFree"]) // 1024),
        "pool": pool,
        "meter_epoch": METER_EPOCH,
        "proxy_traffic": proxy_traffic,
    }
    env_path = os.environ.get("FS_ENV_FILE", "/etc/flaresolverr-go/flaresolverr.env")
    if os.access(env_path, os.R_OK):
        with open(env_path, encoding="utf-8") as f:
            if any(line.strip() == f"PROXY_URL=socks5://127.0.0.1:{DIRECT_PORT}" for line in f):
                with DIRECT_LOCK:
                    status["direct_tx_bytes"] = DIRECT_TX_BYTES
                    status["direct_rx_bytes"] = DIRECT_RX_BYTES
    return status


def restart_service():
    try:
        os.remove(os.environ.get("FS_WATCHDOG_STATE", "/run/flaresolverr-go-watchdog.state"))
    except FileNotFoundError:
        pass
    subprocess.run(["systemctl", "restart", "flaresolverr-go"], check=True, capture_output=True, text=True, timeout=60)
    deadline = time.monotonic() + float(os.environ.get("FS_HEALTH_WAIT_SECS", "45"))
    while time.monotonic() < deadline:
        try:
            code, d = fetch_health()
            if code == 200 and isinstance(d, dict) and d.get("status") == "ok":
                return
        except (OSError, ValueError):
            pass
        time.sleep(0.5)
    tail = ""
    with suppress(OSError, subprocess.SubprocessError):
        tail = subprocess.run(
            ["journalctl", "-u", "flaresolverr-go", "-n", "20", "--no-pager", "-o", "cat"],
            capture_output=True, text=True, timeout=5,
        ).stdout.strip()
    msg = "flaresolverr-go did not become healthy after restart"
    raise RuntimeError(f"{msg}: {tail}" if tail else msg)


class Handler(BaseHTTPRequestHandler):
    def send_json(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def route(self):
        path = self.path.split("?", 1)[0]
        if path not in ROUTES:
            return self.send_json(404, {"ok": False, "error": "not found"})
        if self.command != ROUTES[path]:
            return self.send_json(405, {"ok": False, "error": "method not allowed"})
        if path == "/status":
            try:
                status = collect_status()
            except (subprocess.TimeoutExpired, OSError, ValueError) as exc:
                return self.send_json(500, {"ok": False, "error": str(exc)})
            return self.send_json(200, status)
        if path == "/relay":
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 1 <= length <= 65536:
                    raise ValueError("Content-Length must be between 1 and 65536")
                body = self.rfile.read(length)
                if len(body) != length:
                    raise ValueError("incomplete request body")
                payload = json.loads(body)
                if not isinstance(payload, dict):
                    raise ValueError("expected a JSON object")
                proxy_id = payload.get("proxy_id")
                bind_ip = proxy_loopback_ip(proxy_id)
                sub_id = payload.get("subscription_id")
                if sub_id is not None and (not isinstance(sub_id, int) or isinstance(sub_id, bool) or sub_id <= 0):
                    raise ValueError("subscription_id must be a positive integer or null")
                scheme, host, port = parse_upstream_endpoint(payload.get("endpoint"))
            except (ValueError, RecursionError) as exc:
                return self.send_json(400, {"ok": False, "error": str(exc)})
            try:
                entry = ensure_relay(proxy_id, sub_id, scheme, host, port, bind_ip)
            except (OSError, ValueError, OverflowError, RuntimeError) as exc:
                return self.send_json(500, {"ok": False, "error": str(exc)})
            with entry.lock:
                tx, rx = entry.tx_bytes, entry.rx_bytes
            return self.send_json(200, {
                "ok": True, "local_url": f"{scheme}://{entry.bind_ip}:{entry.bind_port}",
                "meter_epoch": METER_EPOCH, "tx_bytes": tx, "rx_bytes": rx,
            })
        if not ACTION_LOCK.acquire(blocking=False):
            return self.send_json(409, {"ok": False, "error": "node action already in progress"})
        try:
            if path == "/restart":
                restart_service()
            else:
                subprocess.run([os.environ.get("FS_MANAGER_BIN", "/usr/local/sbin/flaresolverr-go.sh"), "update"],
                               check=True, capture_output=True, text=True, timeout=180)
            self.send_json(200, collect_status())
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, RuntimeError, OSError) as exc:
            msg = str(exc)
            if isinstance(exc, subprocess.CalledProcessError):
                detail = (exc.stderr or "").strip() or (exc.stdout or "").strip()
                msg = f"{msg}: {detail}" if detail else msg
            self.send_json(500, {"ok": False, "error": msg})
        finally:
            ACTION_LOCK.release()

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = route

    def log_message(self, fmt, *args):
        if len(args) > 1 and str(args[1]).isdigit() and 200 <= int(args[1]) < 400:
            return
        super().log_message(fmt, *args)


if __name__ == "__main__":
    direct_listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    direct_listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    direct_listener.bind(("127.0.0.1", int(os.environ.get("FS_DIRECT_PORT", "18190"))))
    direct_listener.listen(128)
    DIRECT_PORT = direct_listener.getsockname()[1]
    http_server = ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("FS_CTL_PORT", "8192"))), Handler)
    threading.Thread(target=accept_direct_clients, args=(direct_listener,), daemon=True).start()
    if notify_sock := os.environ.get("NOTIFY_SOCKET"):
        if notify_sock.startswith("@"):
            notify_sock = "\0" + notify_sock[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notifier:
            notifier.sendto(b"READY=1", notify_sock)
    http_server.serve_forever()
EOF
chmod 0755 "$CTL"

cat > "$CTL_SERVICE" <<'EOF'
[Unit]
Description=FlareSolverr-Go local control daemon
After=network.target
Before=flaresolverr-go.service
[Service]
Type=notify
User=root
ExecStart=/usr/local/libexec/flaresolverr-go-ctl
LimitNOFILE=65535
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF

cat > "$NGINX_CONF" <<EOF
server {
    listen 0.0.0.0:$PORT;
    server_name _;
    access_log /var/log/nginx/flaresolverr-go-access.log;
    error_log /var/log/nginx/flaresolverr-go-error.log warn;

    client_max_body_size 16m;
    location /_node/ {
        auth_basic "FlareSolverr-Go API";
        auth_basic_user_file $HTPASSWD;

        proxy_pass http://127.0.0.1:8192/;
        proxy_http_version 1.1;
        proxy_set_header Host 127.0.0.1;
        proxy_connect_timeout 5s;
        proxy_send_timeout 650s;
        proxy_read_timeout 650s;
        proxy_buffering off;
    }

    location / {
        auth_basic "FlareSolverr-Go API";
        auth_basic_user_file $HTPASSWD;

        proxy_pass http://127.0.0.1:8191;
        proxy_http_version 1.1;
        proxy_set_header Host 127.0.0.1;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_connect_timeout 10s;
        proxy_send_timeout 650s;
        proxy_read_timeout 650s;
        proxy_buffering off;
    }
}
EOF

nginx -t
systemctl daemon-reload
systemctl enable --now nginx
rm -f "$CTL_PENDING"
systemctl enable flaresolverr-go-ctl.service
systemctl restart flaresolverr-go-ctl.service
systemctl enable "$APP"
systemctl restart "$APP"
systemctl enable --now flaresolverr-go-watchdog.timer
systemctl reload nginx

install -d -m 0755 "$(dirname "$INSTALLER")"
install -m 0755 "$0" "$INSTALLER"
curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/$BRANCH/manage_flaresolverr_go.sh" -o "$MANAGER"
chmod 0755 "$MANAGER"
ln -sfn "$MANAGER" /usr/local/bin/flaresolverr-go.sh
ln -sfn "$MANAGER" /usr/local/sbin/flaresolverr-go-manage

log "Waiting for internal API and browser pool to become ready..."
READY=0
for _ in $(seq 1 180); do
  if curl -fsS --max-time 4 http://127.0.0.1:8191/health >/dev/null 2>&1; then READY=1; break; fi
  if ! systemctl is-active --quiet "$APP"; then
    journalctl -u "$APP" -n 80 --no-pager >&2 || true
    die "Service exited during startup."
  fi
  sleep 1
done
[[ "$READY" == 1 ]] || {
  journalctl -u "$APP" -n 100 --no-pager >&2 || true
  die "Internal API did not become healthy within 180 seconds."
}

make_netrc "$TMP/netrc" "$USERNAME" "$PASSWORD"
CODE=""
for _ in $(seq 1 20); do
  CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:$PORT/health" || true)"
  [[ "$CODE" == "401" ]] && break
  sleep 1
done
[[ "$CODE" == "401" ]] || die "Unauthenticated health check expected 401, got ${CODE:-no response}."
CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --netrc-file "$TMP/netrc" "http://127.0.0.1:$PORT/health" || true)"
[[ "$CODE" == "200" ]] || die "Authenticated health check expected 200, got ${CODE:-no response}."

print_node_info
log "Installed FlareSolverr-Go $FS_RELEASE successfully."
log "Management command: sudo flaresolverr-go.sh help"
log "Before external use, allow TCP $PORT in both the VPS provider firewall and host firewall."
