#!/usr/bin/env bash
set -Eeuo pipefail

APP="flaresolverr-go"
APP_USER="flaresolverr-go"
APP_GROUP="flaresolverr-go"
VERSION="v0.11.1-p2" # keep version and checksums identical to install_flaresolverr_go.sh
BRANCH="master"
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
CTL="/usr/local/libexec/flaresolverr-go-ctl"
CTL_SERVICE="/etc/systemd/system/flaresolverr-go-ctl.service"
CTL_PENDING="/run/flaresolverr-go-ctl.pending"
NGINX_CONF="/etc/nginx/conf.d/flaresolverr-go.conf"
INSTALLER="/usr/local/lib/flaresolverr-go/install_flaresolverr_go.sh"
MANAGER="/usr/local/sbin/flaresolverr-go.sh"
LEGACY="/usr/local/sbin/flaresolverr-go-manage"
BIN_LINK="/usr/local/bin/flaresolverr-go.sh"
NODE_FILE="/root/flaresolverr-go-node.txt"
BACKUPS="/var/backups/flaresolverr-go"

SHA_AMD64="b8365199981f6f12d6ee70c19bcc6d2d9cf371319b0d3d4ed594dd9dfdf047e7"
SHA_ARM64="f68ea41a1aad91f06abb91783346b66e6cd762ef842658256560eeb600d63796"
RELEASE_URL="https://github.com/dovetaill/crawl_tools/releases/download/flaresolverr-go-$VERSION"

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
make_curl_auth(){ # FILE USER PASSWORD: curl config; unlike a quoted netrc, it also works with curl < 7.84 (Ubuntu 22.04)
  local file="$1" auth="$2:$3"
  auth="${auth//\\/\\\\}"
  auth="${auth//\"/\\\"}"
  umask 077
  printf 'user = "%s"\n' "$auth" > "$file"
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
  for i in $(seq 1 "${FS_HEALTH_WAIT:-180}"); do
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
  local auth_file="$1" unauth auth
  unauth="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:$FS_PORT/health" || true)"
  [[ "$unauth" == "401" ]] || die "Unauthenticated health check expected 401, got ${unauth:-no response}."
  auth="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 --config "$auth_file" "http://127.0.0.1:$FS_PORT/health" || true)"
  [[ "$auth" == "200" ]] || die "Authenticated health check expected 200, got ${auth:-no response}."
  echo "Health checks passed: unauthenticated=401, authenticated=200."
}
api_test(){
  local target="$1" timeout_ms="$2" auth_file="$3" response payload elapsed rc
  [[ "$timeout_ms" =~ ^[0-9]+$ ]] && (( timeout_ms >= 1000 && timeout_ms <= 300000 )) || die "maxTimeout must be 1000-300000 milliseconds."
  response="$(mktemp)"
  payload="$(python3 -c 'import json,sys; print(json.dumps({"cmd":"request.get","url":sys.argv[1],"maxTimeout":int(sys.argv[2])}))' "$target" "$timeout_ms")"
  log "Requesting $target (maxTimeout=${timeout_ms}ms)..."
  if ! elapsed="$(curl -sS --connect-timeout 10 --max-time "$((timeout_ms/1000+90))" \
      --config "$auth_file" -H 'Content-Type: application/json' \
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
download_binary(){ # leaves the verified binary at $BIN.new
  local asset sha tmp
  case "$(uname -m)" in
    x86_64|amd64) asset="flaresolverr-go_${VERSION#v}_linux_amd64"; sha="$SHA_AMD64" ;;
    aarch64|arm64) asset="flaresolverr-go_${VERSION#v}_linux_arm64"; sha="$SHA_ARM64" ;;
    *) die "Unsupported CPU architecture: $(uname -m)" ;;
  esac
  tmp="$(mktemp -d)"
  curl -fL --retry 3 --connect-timeout 20 "$RELEASE_URL/$asset" -o "$tmp/$asset"
  echo "$sha  $tmp/$asset" | sha256sum -c -
  install -m 0755 "$tmp/$asset" "$BIN.new"
  rm -rf "$tmp"
}
wait_idle(){ # SECONDS: returns once no request is running (seen twice in a row), or 1 if still busy
  local end=$((SECONDS + $1)) seen=0 health
  while :; do
    health="$(curl -fsS --max-time 4 http://127.0.0.1:8191/health)" || return 0 # already down: nothing to interrupt
    if python3 -c 'import json,sys; p=json.load(sys.stdin)["pool"]; sys.exit(p["available"] < p.get("size", 1))' <<<"$health"; then
      seen=$((seen + 1))
      (( seen >= 2 )) && return 0
    else
      seen=0
    fi
    (( SECONDS < end )) || return 1
    sleep 0.5
  done
}
backup_node(){ # sets BACKUP; keeps the newest five
  BACKUP="$BACKUPS/$(date +%Y%m%d-%H%M%S)-${FS_VERSION#v}"
  install -d -m 0700 "$BACKUPS" "$BACKUP"
  cp -a "$BIN" "$BACKUP/$APP"
  cp -a "$CONFIG" "$ENVFILE" "$UNIT" "$NGINX_CONF" "$CTL" "$BACKUP/"
  echo "${FS_VERSION#v}" > "$BACKUP/VERSION"
  (cd "$BACKUP" && sha256sum "$APP" VERSION > SHA256SUMS)
  ls -1d "$BACKUPS"/*/ | head -n -5 | xargs -r rm -rf --
}
restore_binary(){ # DIR
  (cd "$1" && sha256sum -c --quiet SHA256SUMS) || die "Backup $1 is damaged."
  install -m 0755 "$1/$APP" "$BIN.new" || return 1
  wait_idle "${FS_IDLE_WAIT:-45}" || true
  mv -f "$BIN.new" "$BIN" &&
    sed -i "s/^FS_VERSION=.*/FS_VERSION=v$(<"$1/VERSION")/" "$CONFIG" &&
    systemctl restart "$APP" && wait_internal_health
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
  set-pool <1-16|auto>           Pin browser pool size in node.conf (or reset to auto) and apply tuning
  update                         Refresh scripts, back up, install the pinned binary; keeps the node's settings
  rollback [BACKUP_DIR]          Restore the binary of the latest (or given) backup in /var/backups/flaresolverr-go
  wait-idle [SECONDS]            Wait until no request is running (default 45)
  apply-tuning                   Apply latest env/cgroup tuning; install/enable watchdog and control daemon
  refresh-scripts                Refresh local installer and manager scripts
  uninstall                      Remove FlareSolverr-Go only
EOF
    ;;
  status)
    load
    echo "Version: $FS_VERSION | API user: $FS_USER | Public port: $FS_PORT | Pool override: ${FS_POOL_SIZE:-auto}"
    systemctl --no-pager status "$APP" || true
    printf 'Watchdog timer: '
    systemctl is-active flaresolverr-go-watchdog.timer || true
    printf 'Control daemon: '
    systemctl is-active flaresolverr-go-ctl.service || true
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
    auth_file="$(mktemp)"
    trap 'rm -f "$auth_file"' EXIT
    make_curl_auth "$auth_file" "$FS_USER" "$REPLY"
    health_checks "$auth_file"
    api_test "https://example.com" 30000 "$auth_file"
    ;;
  test-target|test-cloudflare)
    root; load
    target="${1:-https://czbooks.net/n/s6kfa8/s6og98fd?chapterNumber=12}"
    timeout_ms="${2:-120000}"
    read_password "API password: " no-confirm
    auth_file="$(mktemp)"
    trap 'rm -f "$auth_file"' EXIT
    make_curl_auth "$auth_file" "$FS_USER" "$REPLY"
    health_checks "$auth_file"
    api_test "$target" "$timeout_ms" "$auth_file"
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
  set-pool)
    root; load
    arg="${1:-}"
    if [[ $# -eq 1 && "$arg" == auto ]]; then
      sed -i '/^FS_POOL_SIZE=/d' "$CONFIG"
      unset FS_POOL_SIZE
    elif [[ $# -eq 1 && "$arg" =~ ^[0-9]+$ ]] && (( 10#$arg >= 1 && 10#$arg <= 16 )); then
      sed -i -e "\$a FS_POOL_SIZE=$((10#$arg))" -e '/^FS_POOL_SIZE=/d' "$CONFIG"
    else
      die "Usage: sudo flaresolverr-go.sh set-pool <1-16|auto>"
    fi
    exec "$MANAGER" apply-tuning
    ;;
  update)
    root; load
    if [[ "${FS_UPDATE_REFRESHED:-0}" != "1" ]]; then
      "$MANAGER" refresh-scripts
      FS_UPDATE_REFRESHED=1 exec "$MANAGER" update
    fi
    echo "Updating FlareSolverr-Go to pinned $VERSION..."
    download_binary
    BACKUP=""
    if [[ -e "$BIN" ]] && ! cmp -s "$BIN.new" "$BIN"; then backup_node; fi
    wait_idle "${FS_IDLE_WAIT:-45}" || echo "Still busy after waiting; restarting anyway."
    mv -f "$BIN.new" "$BIN"
    sed -i "s/^FS_VERSION=.*/FS_VERSION=$VERSION/" "$CONFIG"
    # The control daemon stops an update after 180 s; a version that hangs must be rolled back before that.
    if ! FS_HEALTH_WAIT=60 FS_FORCE_RESTART=1 FS_KEEP_CONFIG=1 "$MANAGER" apply-tuning; then
      [[ -n "$BACKUP" ]] || die "Update failed."
      restore_binary "$BACKUP" || die "Update failed and the previous version did not become healthy. Inspect journalctl."
      die "Update failed; restored the previous version from $BACKUP."
    fi
    ;;
  rollback)
    root; load
    dir="${1:-$(ls -1d "$BACKUPS"/*/ 2>/dev/null | tail -1)}"
    [[ -n "$dir" ]] || die "No backup found in $BACKUPS."
    restore_binary "${dir%/}" || die "Service did not become healthy. Inspect journalctl."
    echo "Restored FlareSolverr-Go $(<"${dir%/}/VERSION") from ${dir%/}."
    ;;
  wait-idle)
    wait_idle "${1:-45}"
    ;;
  apply-tuning)
    root; load
    compute_tuning
    changed="${FS_FORCE_RESTART:-0}"
    keep="${FS_KEEP_CONFIG:-0}" # set by update: add missing settings, never change existing ones
    for kv in HEADLESS=true EGRESS_GUARD=true ALLOW_LOCAL_PROXIES=true BROWSER_POOL_SIZE="$FS_TUNE_POOL" \
              MAX_MEMORY_MB="$FS_TUNE_MAXMEM_MB" MAX_SESSIONS="$FS_TUNE_POOL" \
              MAX_TIMEOUT=90s RATE_LIMIT_ENABLED=false; do
      grep -Fqx "$kv" "$ENVFILE" && continue
      if grep -q "^${kv%%=*}=" "$ENVFILE"; then
        (( keep )) && continue
        sed -i "s/^${kv%%=*}=.*/$kv/" "$ENVFILE"
      else
        printf '%s\n' "$kv" >> "$ENVFILE"
      fi
      changed=1
    done
    browser_path="$(sed -n 's/^BROWSER_PATH=//p' "$ENVFILE")"
    case "$browser_path" in
      /usr/bin/chromium) real_bin="${FS_REAL_CHROMIUM_BIN:-/usr/lib/chromium/chromium}" ;;
      /usr/bin/google-chrome-stable) real_bin="${FS_REAL_CHROME_BIN:-/opt/google/chrome/chrome}" ;;
      *) real_bin="" ;;
    esac
    if [[ -x "$real_bin" ]]; then
      sed -i "s|^BROWSER_PATH=.*|BROWSER_PATH=$real_bin|" "$ENVFILE"
      changed=1
    fi
    service="$(sed -n '/^\[Service\]$/,/^\[/p' "$UNIT")"
    for kv in TasksMax="$FS_TUNE_TASKS_MAX" MemoryMax="${FS_TUNE_MEMMAX_MB}M"; do
      grep -Fqx "$kv" <<<"$service" && continue
      if grep -q "^${kv%%=*}=" <<<"$service"; then
        (( keep )) && continue
        sed -i "/^\[Service\]$/,/^\[/s/^${kv%%=*}=.*/$kv/" "$UNIT"
      else
        sed -i "/^\[Service\]$/a $kv" "$UNIT"
      fi
      changed=1
    done
    if (( ! keep )) && grep -Eq '^(MemoryHigh|CPUQuota)=' "$UNIT"; then
      sed -i -E '/^(MemoryHigh|CPUQuota)=/d' "$UNIT"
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
    ctl_old="$(cat "$CTL" "$CTL_SERVICE" 2>/dev/null || true)"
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
    ctl_changed=0
    [[ "$ctl_old" == "$(cat "$CTL" "$CTL_SERVICE")" ]] || ctl_changed=1
    systemctl daemon-reload
    systemctl enable --now flaresolverr-go-watchdog.timer
    ctl_was_active=0
    systemctl is-active --quiet flaresolverr-go-ctl.service && ctl_was_active=1
    if (( ctl_was_active && ctl_changed )); then
      touch "$CTL_PENDING"
    fi
    systemctl enable flaresolverr-go-ctl.service
    if (( ! ctl_was_active )); then
      systemctl start flaresolverr-go-ctl.service
    fi
    if (( ctl_was_active )) && { (( ctl_changed )) || [[ -e "$CTL_PENDING" ]]; }; then
      ctl_pending=1
    else
      ctl_pending=0
      rm -f "$CTL_PENDING"
      if ! grep -Fqx 'PROXY_URL=socks5://127.0.0.1:18190' "$ENVFILE"; then
        sed -i '/^PROXY_URL=/d' "$ENVFILE"
        printf '%s\n' 'PROXY_URL=socks5://127.0.0.1:18190' >> "$ENVFILE"
        changed=1
      fi
    fi
    if ! grep -Fq 'location /_node/' "$NGINX_CONF" || grep -Fq 'proxy_read_timeout 200s;' "$NGINX_CONF" || grep -Fq 'proxy_send_timeout 200s;' "$NGINX_CONF"; then
      cp -a "$NGINX_CONF" "$NGINX_CONF.bak"
      cat > "$NGINX_CONF" <<EOF
server {
    listen 0.0.0.0:$FS_PORT;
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
      if nginx -t && systemctl reload nginx; then
        rm -f "$NGINX_CONF.bak"
      else
        mv -f "$NGINX_CONF.bak" "$NGINX_CONF"
        nginx -t && systemctl reload nginx || true
        die "Nginx rejected $NGINX_CONF after adding /_node/ proxy; previous configuration restored."
      fi
    fi
    if (( changed )) || ! systemctl is-active --quiet "$APP" || ! curl -fsS --max-time 5 http://127.0.0.1:8191/health >/dev/null; then
      echo "Restarting $APP..."
      systemctl restart "$APP"
      wait_internal_health || die "Service did not become healthy after tuning. Inspect journalctl."
    fi
    # POST /_node/update runs in the control daemon's cgroup. Let it reply before restarting.
    if (( ctl_pending )); then
      systemd-run --quiet --collect --on-active=45s --timer-property=AccuracySec=1s \
        /bin/sh -c '"$2" wait-idle 60; systemctl restart flaresolverr-go-ctl.service && rm -f "$1" && exec env FS_KEEP_CONFIG="$3" "$2" apply-tuning' _ "$CTL_PENDING" "$MANAGER" "$keep"
    fi
    echo "Tuning applied; watchdog timer and control daemon enabled."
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
    systemctl disable --now flaresolverr-go-ctl.service 2>/dev/null || true
    systemctl disable --now flaresolverr-go-watchdog.timer 2>/dev/null || true
    systemctl disable --now "$APP" 2>/dev/null || true
    rm -f "$UNIT" "$NGINX_CONF" "$HTPASSWD" "$CONFIG" "$ENVFILE" "$BIN" "$WRAPPER"
    rm -f "$WATCHDOG" "$WATCHDOG_SERVICE" "$WATCHDOG_TIMER" "$WATCHDOG_STATE" "$CTL" "$CTL_SERVICE" "$CTL_PENDING"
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
