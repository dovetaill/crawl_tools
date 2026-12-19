#!/usr/bin/env bash
set -Eeuo pipefail

APP="flaresolverr-go"
APP_USER="flaresolverr-go"
APP_GROUP="flaresolverr-go"
VERSION="v0.11.1"
BRANCH="feature/flaresolverr-go"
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
WATCHDOG_STATE="/run/flaresolverr-go-watchdog.state"
NGINX_CONF="/etc/nginx/conf.d/flaresolverr-go.conf"
INSTALLER="/usr/local/lib/flaresolverr-go/install_flaresolverr_go.sh"
MANAGER="/usr/local/sbin/flaresolverr-go.sh"
LEGACY="/usr/local/sbin/flaresolverr-go-manage"
BIN_LINK="/usr/local/bin/flaresolverr-go.sh"
NODE_FILE="/root/flaresolverr-go-node.txt"

SHA_AMD64="abbb6d6cd40cff6a88aa3938cea82b9131f847322469e2359f181fa9e550a0c1"
SHA_ARM64="59b11e0ff9a2724662c3ca1b865b8b555d5012c3b7976028e383a6033a8ec920"

log(){ echo "[flaresolverr-go] $*"; }
die(){ echo "[flaresolverr-go] ERROR: $*" >&2; exit 1; }
root(){ [[ $(id -u) -eq 0 ]] || die "Run with sudo/root."; }
load(){
  [[ -r "$CONFIG" ]] || die "FlareSolverr-Go is not installed."
  source "$CONFIG"
  [[ "${FS_USER:-}" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "Invalid saved API username."
  valid_port "${FS_PORT:-}" || die "Invalid saved API port."
}
valid_port(){
  [[ ${1:-} =~ ^[0-9]{5}$ ]] && (( 10#${1} >= 49152 && 10#${1} <= 65535 ))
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
read_password(){
  local prompt="${1:-API password: }" confirm_mode="${2:-confirm}" pass confirm
  read -r -s -p "$prompt" pass; echo
  [[ -n "$pass" ]] || die "Password cannot be empty."
  (( ${#pass} >= 12 )) || die "Use a password of at least 12 characters."
  if [[ "$confirm_mode" == "confirm" ]]; then
    read -r -s -p "Confirm password: " confirm; echo
    [[ "$pass" == "$confirm" ]] || die "Passwords do not match."
  fi
  REPLY="$pass"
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
write_node_info(){
  local pass="$1" public_ip pass_encoded api_url
  public_ip="$(get_public_ip)"
  [[ -n "$public_ip" ]] || public_ip="<PUBLIC_IP>"
  pass_encoded="$(printf '%s' "$pass" | urlencode_stdin)"
  api_url="http://$FS_USER:$pass_encoded@$public_ip:$FS_PORT/v1"
  umask 077
  {
    printf 'API_URL=%s\n' "$api_url"
    printf 'HEALTH_URL=http://%s:%s/health\n' "$public_ip" "$FS_PORT"
    printf 'USERNAME=%s\nPORT=%s\n' "$FS_USER" "$FS_PORT"
  } > "$NODE_FILE"
  chmod 0600 "$NODE_FILE"
  echo "FlareSolverr-Go API URL:"
  echo "$api_url"
  echo "Saved to $NODE_FILE (root-only)."
  [[ "$public_ip" != "<PUBLIC_IP>" ]] || echo "Public IPv4 discovery failed; replace <PUBLIC_IP> with this VPS address."
}
wait_internal_health(){
  local i
  for i in $(seq 1 180); do
    if curl -fsS --max-time 4 http://127.0.0.1:8191/health >/dev/null 2>&1; then return 0; fi
    if ! systemctl is-active --quiet "$APP"; then
      journalctl -u "$APP" -n 80 --no-pager >&2 || true
      return 1
    fi
    sleep 1
  done
  journalctl -u "$APP" -n 100 --no-pager >&2 || true
  return 1
}
health_checks(){
  local netrc="$1" unauth auth
  unauth="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:$FS_PORT/health" || true)"
  [[ "$unauth" == "401" ]] || die "Unauthenticated health check expected 401, got ${unauth:-no response}."
  auth="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --netrc-file "$netrc" "http://127.0.0.1:$FS_PORT/health" || true)"
  [[ "$auth" == "200" ]] || die "Authenticated health check expected 200, got ${auth:-no response}."
  echo "Health checks passed: unauthenticated=401, authenticated=200."
}
api_test(){
  local target="$1" timeout_ms="$2" netrc="$3" response payload elapsed rc
  [[ "$timeout_ms" =~ ^[0-9]+$ ]] && (( timeout_ms >= 1000 && timeout_ms <= 300000 )) || die "maxTimeout must be 1000-300000 milliseconds."
  response="$(mktemp)"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"cmd":"request.get","url":sys.argv[1],"maxTimeout":int(sys.argv[2])}))' "$target" "$timeout_ms")"
  log "Requesting $target (maxTimeout=${timeout_ms}ms)..."
  if ! elapsed="$(curl -sS --connect-timeout 10 --max-time "$((timeout_ms/1000+90))" \
      --netrc-file "$netrc" -H 'Content-Type: application/json' \
      -d "$payload" -o "$response" -w '%{time_total}' \
      "http://127.0.0.1:$FS_PORT/v1")"; then
    rm -f "$response"
    die "API request failed or client timeout elapsed. Inspect: journalctl -u $APP -n 100"
  fi
  if python3 - "$response" "$elapsed" <<'PY'
import json,sys
path,elapsed=sys.argv[1],sys.argv[2]
try:
    data=json.load(open(path,encoding="utf-8"))
except Exception as exc:
    raise SystemExit(f"Response was not valid JSON: {exc}")
if data.get("status") != "ok":
    raise SystemExit("Solver returned status=error: "+str(data.get("message","unknown error")))
sol=data.get("solution") or {}
start=data.get("startTimestamp")
end=data.get("endTimestamp")
duration=(end-start) if isinstance(start,(int,float)) and isinstance(end,(int,float)) else None
print("API status: OK")
print("Target HTTP status:",sol.get("status","unknown"))
print("Client elapsed: %.3f s" % float(elapsed))
if duration is not None:
    print("Solver elapsed: %.0f ms" % duration)
cookies=sol.get("cookies") or []
print("Cookie count:",len(cookies))
print("Cookie names:",", ".join(sorted({str(c.get("name","")) for c in cookies if isinstance(c,dict)})) or "(none)")
if isinstance(sol.get("status"),int) and not (200 <= sol["status"] < 400):
    raise SystemExit("The solver returned a non-success target HTTP status.")
PY
  then
    rc=0
  else
    rc=$?
  fi
  rm -f "$response"
  return "$rc"
}
download_binary(){
  local asset sha tmp found
  case "$(uname -m)" in
    x86_64|amd64) asset="flaresolverr-go_0.11.1_linux_amd64.tar.gz"; sha="$SHA_AMD64" ;;
    aarch64|arm64) asset="flaresolverr-go_0.11.1_linux_arm64.tar.gz"; sha="$SHA_ARM64" ;;
    *) die "Unsupported CPU architecture: $(uname -m)" ;;
  esac
  tmp="$(mktemp -d)"
  curl -fL --retry 3 --connect-timeout 20 \
    "https://github.com/Rorqualx/flaresolverr-go/releases/download/$VERSION/$asset" \
    -o "$tmp/$asset"
  echo "$sha  $tmp/$asset" | sha256sum -c -
  mkdir "$tmp/unpack"
  tar -xzf "$tmp/$asset" -C "$tmp/unpack"
  found="$(find "$tmp/unpack" -type f -name flaresolverr -print -quit)"
  [[ -n "$found" ]] || { rm -rf "$tmp"; die "Release archive did not contain flaresolverr."; }
  install -m 0755 "$found" "$BIN.new"
  mv -f "$BIN.new" "$BIN"
  rm -rf "$tmp"
}
cmd="${1:-help}"
shift || true
case "$cmd" in
  help|-h|--help)
    cat <<'EOF'
Usage: sudo flaresolverr-go.sh COMMAND [ARGS]

Commands:
  status                         Show service and public listener
  start | stop | restart         Control the service
  logs                           Follow service logs
  show-url                       Print public API URL (asks for password)
  test                           Test auth + request.get https://example.com
  test-target [URL] [MS]         Test a target URL; default is czbooks, 120000ms
  set-credentials [NEW_USER]     Change API username/password
  set-port PORT                  Change public port (49152-65535)
  update                         Update pinned FlareSolverr-Go binary
  apply-tuning                   Apply latest env/cgroup tuning and install/enable watchdog
  refresh-scripts                Refresh local installer and manager scripts
  uninstall                      Remove FlareSolverr-Go only
EOF
    ;;
  status)
    load
    echo "Version: $FS_VERSION | API user: $FS_USER | Public port: $FS_PORT"
    systemctl --no-pager status "$APP" || true
    printf 'Watchdog timer: '
    systemctl is-active flaresolverr-go-watchdog.timer || true
    ss -ltnp | grep ":$FS_PORT" || true
    ;;
  start|stop|restart)
    root
    systemctl "$cmd" "$APP"
    if [[ "$cmd" != "stop" ]]; then
      wait_internal_health || die "Service did not become healthy."
      echo "Internal API is healthy."
    fi
    ;;
  logs)
    journalctl -u "$APP" -f
    ;;
  show-url)
    root; load
    read_password "API password: " no-confirm
    write_node_info "$REPLY"
    ;;
  test)
    root; load
    read_password "API password: " no-confirm
    netrc="$(mktemp)"
    trap 'rm -f "$netrc"' EXIT
    make_netrc "$netrc" "$FS_USER" "$REPLY"
    health_checks "$netrc"
    api_test "https://example.com" 30000 "$netrc"
    ;;
  test-target|test-cloudflare)
    root; load
    target="${1:-https://czbooks.net/n/s6kfa8/s6og98fd?chapterNumber=12}"
    timeout_ms="${2:-120000}"
    read_password "API password: " no-confirm
    netrc="$(mktemp)"
    trap 'rm -f "$netrc"' EXIT
    make_netrc "$netrc" "$FS_USER" "$REPLY"
    health_checks "$netrc"
    api_test "$target" "$timeout_ms" "$netrc"
    ;;
  set-credentials)
    root; load
    new_user="${1:-$FS_USER}"
    [[ "$new_user" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "Invalid username."
    read_password "New API password: " confirm
    pass="$REPLY"
    tmp="$(mktemp)"
    printf '%s\n' "$pass" | htpasswd -B -i -c "$tmp" "$new_user" >/dev/null
    cp -a "$HTPASSWD" "$HTPASSWD.bak"
    cp -a "$CONFIG" "$CONFIG.bak"
    install -m 0640 "$tmp" "$HTPASSWD"
    rm -f "$tmp"
    sed -i "s/^FS_USER=.*/FS_USER=$new_user/" "$CONFIG"
    secure_auth_files
    if nginx -t && systemctl reload nginx; then
      rm -f "$HTPASSWD.bak" "$CONFIG.bak" "$NODE_FILE"
      FS_USER="$new_user"
      write_node_info "$pass"
      echo "Credentials updated."
    else
      mv -f "$HTPASSWD.bak" "$HTPASSWD"
      mv -f "$CONFIG.bak" "$CONFIG"
      nginx -t && systemctl reload nginx || true
      die "Credential update failed; previous credentials restored."
    fi
    ;;
  set-port)
    root; load
    new_port="${1:-}"
    valid_port "$new_port" || die "Port must be 49152-65535."
    if [[ "$new_port" != "$FS_PORT" ]] && ss -ltnH | awk -v p=":$new_port" '$4 ~ (p "$") {f=1} END{exit !f}'; then
      die "Port $new_port is already in use."
    fi
    cp -a "$NGINX_CONF" "$NGINX_CONF.bak"
    cp -a "$CONFIG" "$CONFIG.bak"
    sed -i -E "s/^[[:space:]]*listen[[:space:]]+0\\.0\\.0\\.0:[0-9]+;/    listen 0.0.0.0:$new_port;/" "$NGINX_CONF"
    grep -q "listen 0.0.0.0:$new_port;" "$NGINX_CONF" || die "Could not update Nginx listen port."
    sed -i "s/^FS_PORT=.*/FS_PORT=$new_port/" "$CONFIG"
    if nginx -t && systemctl reload nginx; then
      rm -f "$NGINX_CONF.bak" "$CONFIG.bak" "$NODE_FILE"
      echo "Public port changed to $new_port. Update firewall/security-group rules."
      echo "Run 'sudo flaresolverr-go.sh show-url' to print the new API URL."
    else
      mv -f "$NGINX_CONF.bak" "$NGINX_CONF"
      mv -f "$CONFIG.bak" "$CONFIG"
      nginx -t && systemctl reload nginx || true
      die "Port update failed; previous configuration restored."
    fi
    ;;
  update)
    root; load
    echo "Updating FlareSolverr-Go to pinned $VERSION..."
    download_binary
    systemctl restart "$APP"
    wait_internal_health || die "Updated binary installed but service health check failed. Inspect journalctl."
    sed -i "s/^FS_VERSION=.*/FS_VERSION=$VERSION/" "$CONFIG"
    echo "Updated to $VERSION. Credentials, port and settings were preserved."
    ;;
  apply-tuning)
    root; load
    changed=0
    for kv in MAX_MEMORY_MB=1200 MAX_TIMEOUT=90s; do
      grep -Fqx "$kv" "$ENVFILE" && continue
      if grep -q "^${kv%%=*}=" "$ENVFILE"; then
        sed -i "s/^${kv%%=*}=.*/$kv/" "$ENVFILE"
      else
        printf '%s\n' "$kv" >> "$ENVFILE"
      fi
      changed=1
    done
    if ! grep -Fqx 'TasksMax=1024' "$UNIT"; then
      if grep -q '^TasksMax=' "$UNIT"; then
        sed -i 's/^TasksMax=.*/TasksMax=1024/' "$UNIT"
      else
        sed -i '/^\[Service\]$/a TasksMax=1024' "$UNIT"
      fi
      changed=1
    fi
    if grep -q '^MemoryHigh=' "$UNIT"; then
      sed -i '/^MemoryHigh=/d' "$UNIT"
      changed=1
    fi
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
    systemctl daemon-reload
    systemctl enable --now flaresolverr-go-watchdog.timer
    if (( changed )) || ! systemctl is-active --quiet "$APP" || ! curl -fsS --max-time 5 http://127.0.0.1:8191/health >/dev/null; then
      echo "Restarting $APP..."
      systemctl restart "$APP"
      wait_internal_health || die "Service did not become healthy after tuning. Inspect journalctl."
    fi
    echo "Tuning applied; watchdog timer enabled."
    ;;
  refresh-scripts)
    root; load
    tmp="$(mktemp -d)"
    curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/$BRANCH/install_flaresolverr_go.sh" -o "$tmp/install.sh"
    curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/$BRANCH/manage_flaresolverr_go.sh" -o "$tmp/manage.sh"
    bash -n "$tmp/install.sh"
    bash -n "$tmp/manage.sh"
    install -m 0755 "$tmp/install.sh" "$INSTALLER"
    install -m 0755 "$tmp/manage.sh" "$MANAGER"
    rm -rf "$tmp"
    echo "Installer and manager scripts refreshed."
    ;;
  uninstall)
    root
    read -r -p "Remove FlareSolverr-Go, Nginx API config, credentials and node URL? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || exit 0
    systemctl disable --now flaresolverr-go-watchdog.timer 2>/dev/null || true
    systemctl disable --now "$APP" 2>/dev/null || true
    rm -f "$UNIT" "$NGINX_CONF" "$HTPASSWD" "$CONFIG" "$ENVFILE" "$BIN" "$WRAPPER"
    rm -f "$WATCHDOG" "$WATCHDOG_SERVICE" "$WATCHDOG_TIMER" "$WATCHDOG_STATE"
    rm -f "$INSTALLER" "$MANAGER" "$LEGACY" "$BIN_LINK" "$NODE_FILE"
    rm -rf "$STATE" /usr/local/lib/flaresolverr-go
    rmdir "$ETC" 2>/dev/null || true
    id "$APP_USER" >/dev/null 2>&1 && userdel "$APP_USER" || true
    getent group "$APP_GROUP" >/dev/null 2>&1 && groupdel "$APP_GROUP" || true
    systemctl daemon-reload
    nginx -t && systemctl reload nginx || true
    echo "Removed FlareSolverr-Go. Nginx, Chromium and Xvfb packages and other sites were retained."
    ;;
  *)
    die "Unknown command: $cmd (run: sudo flaresolverr-go.sh help)"
    ;;
esac
