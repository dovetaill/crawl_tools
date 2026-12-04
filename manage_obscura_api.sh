#!/usr/bin/env bash
set -Eeuo pipefail
APP="obscura-solverr"
APP_USER="obscura-solverr"
APP_GROUP="obscura-solverr"
ETC="/etc/obscura-solverr"
CONFIG="$ETC/config"
HTPASSWD="$ETC/htpasswd"
ENVFILE="$ETC/solverr.env"
STATE="/var/lib/obscura-solverr"
BIN="/usr/local/bin/obscura-solverr"
UNIT="/etc/systemd/system/obscura-solverr.service"
NGINX_CONF="/etc/nginx/conf.d/obscura-solverr.conf"
INSTALLER="/usr/local/lib/obscura-solverr/install_obscura_api.sh"
NODE_FILE="/root/obscura-solverr-node.txt"
MANAGER="/usr/local/sbin/obscura-solverr.sh"
LEGACY="/usr/local/sbin/obscura-solverr-manage"
BIN_LINK="/usr/local/bin/obscura-solverr.sh"

die(){ echo "[obscura] ERROR: $*" >&2; exit 1; }
root(){ [[ $(id -u) -eq 0 ]] || die "Run with sudo/root."; }
load(){ [[ -r "$CONFIG" ]] || die "ObscuraSolverr is not installed."; source "$CONFIG"; }
validport(){ [[ ${1:-} =~ ^[0-9]{5}$ ]] && (( 10#${1} >= 49152 && 10#${1} <= 65535 )); }
urlencode(){ printf '%s' "$1" | python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read(), safe=""))'; }
get_public_ip(){ curl -4fsS --connect-timeout 3 --max-time 6 https://api.ipify.org 2>/dev/null | tr -d '[:space:]' || true; }
nginx_worker(){
  local u
  u="$(nginx -T 2>/dev/null | awk '$1=="user"{gsub(/;/,"",$2);print $2;exit}')"
  [[ -n "$u" ]] || u="$(ps -eo user=,comm= | awk '$2=="nginx" && $1!="root"{print $1;exit}')"
  echo "${u:-www-data}"
}
secure_htpasswd(){
  local u g
  u="$(nginx_worker)"
  g="$(id -gn "$u")"
  chown root:"$g" "$ETC" "$HTPASSWD"
  chmod 0750 "$ETC"
  chmod 0640 "$HTPASSWD"
}
write_node_info(){
  local pass="$1" public_ip user_enc pass_enc api_url
  public_ip="$(get_public_ip)"
  [[ -n "$public_ip" ]] || public_ip="<PUBLIC_IP>"
  user_enc="$(urlencode "$OBSCURA_USER")"
  pass_enc="$(urlencode "$pass")"
  api_url="http://${user_enc}:${pass_enc}@${public_ip}:${OBSCURA_PORT}/v1"
  umask 077
  {
    printf 'API_URL=%s\n' "$api_url"
    printf 'HEALTH_URL=http://%s:%s/health\n' "$public_ip" "$OBSCURA_PORT"
    printf 'USERNAME=%s\nPORT=%s\n' "$OBSCURA_USER" "$OBSCURA_PORT"
  } > "$NODE_FILE"
  chmod 0600 "$NODE_FILE"
  echo "API URL (contains credentials):"
  echo "$api_url"
  echo "Saved to $NODE_FILE (root-only)."
  [[ "$public_ip" != "<PUBLIC_IP>" ]] || echo "Public IPv4 discovery failed; replace <PUBLIC_IP> manually."
}
read_password(){
  local prompt="${1:-API password: }" pass confirm
  read -r -s -p "$prompt" pass; echo
  [[ -n "$pass" ]] || die "Password cannot be empty."
  if [[ "${2:-confirm}" == "confirm" ]]; then
    read -r -s -p "Confirm password: " confirm; echo
    [[ "$pass" == "$confirm" ]] || die "Passwords do not match."
  fi
  REPLY="$pass"
}
test_api(){
  local target_url="${1:-https://example.com}" timeout="${2:-30000}" pass tmp unauth auth payload
  [[ "$timeout" =~ ^[0-9]+$ ]] && (( timeout >= 1000 && timeout <= 300000 )) || die "maxTimeout must be 1000-300000 milliseconds."
  root; load
  read_password "API password: " no-confirm
  pass="$REPLY"
  unauth="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:$OBSCURA_PORT/health" || true)"
  [[ "$unauth" == "401" ]] || die "Unauthenticated health check expected 401, got ${unauth:-no response}."
  auth="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 8 -u "$OBSCURA_USER:$pass" "http://127.0.0.1:$OBSCURA_PORT/health" || true)"
  [[ "$auth" == "200" ]] || die "Authenticated health check expected 200, got ${auth:-no response}."
  payload="$(python3 -c 'import json,sys; print(json.dumps({"cmd":"request.get","url":sys.argv[1],"maxTimeout":int(sys.argv[2])}))' "$target_url" "$timeout")"
  tmp="$(mktemp)"
  if ! curl -fsS --max-time "$((timeout/1000+60))" -u "$OBSCURA_USER:$pass" -H 'Content-Type: application/json' -d "$payload" "http://127.0.0.1:$OBSCURA_PORT/v1" -o "$tmp"; then
    rm -f "$tmp"; die "API request failed; inspect journalctl -u $APP and Nginx error log."
  fi
  python3 - "$tmp" <<'PY'
import json,sys
try:
    data=json.load(open(sys.argv[1],encoding="utf-8"))
except Exception as e:
    raise SystemExit(f"Invalid JSON response: {e}")
if data.get("status") != "ok" or not data.get("solution"):
    raise SystemExit("Solver API returned an error: "+str(data.get("message",data)))
solution=data["solution"]
print("API test: OK")
print("Final URL:",solution.get("url"))
print("HTTP status:",solution.get("status"))
print("Cookies:",len(solution.get("cookies",[])))
PY
  rm -f "$tmp"
  echo "Health checks: unauthenticated=401, authenticated=200"
}
cmd="${1:-help}"
shift || true
case "$cmd" in
  help|-h|--help)
    cat <<'EOF'
Usage: sudo obscura-solverr.sh COMMAND [ARGS]

Commands:
  status                    Show service and listener status
  start | stop | restart    Control ObscuraSolverr
  logs                      Follow service logs
  test [URL] [MS]           Test auth + request.get (default example.com, 30000ms)
  test-cloudflare [URL] [MS] Test Cloudflare challenge (default nowsecure.nl, 180000ms)
  show-url                  Print public API URL with username/password
  set-credentials [USER]    Change API username/password (password entered hidden)
  set-port PORT             Change public port (49152-65535)
  update                    Reinstall the pinned, checksum-verified version
  uninstall                 Remove ObscuraSolverr (keeps Nginx package)
EOF
    ;;
  status)
    load
    echo "Version: $OBSCURA_VERSION | User: $OBSCURA_USER | Port: $OBSCURA_PORT"
    systemctl --no-pager status "$APP" || true
    ss -ltnp | grep ":$OBSCURA_PORT" || true
    ;;
  start|stop|restart)
    root
    systemctl "$cmd" "$APP"
    [[ "$cmd" == "stop" ]] || systemctl reload nginx
    ;;
  logs)
    journalctl -u "$APP" -f
    ;;
  test)
    test_api "${1:-https://example.com}" "${2:-30000}"
    ;;
  test-cloudflare)
    test_api "${1:-https://nowsecure.nl}" "${2:-180000}"
    ;;
  show-url|url)
    root; load
    read_password "API password: " no-confirm
    write_node_info "$REPLY"
    ;;
  set-credentials)
    root; load
    new_user="${1:-$OBSCURA_USER}"
    [[ "$new_user" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "Invalid username."
    read_password "New API password: " confirm
    pass="$REPLY"
    tmp="$(mktemp)"
    printf '%s\n' "$pass" | htpasswd -B -i -c "$tmp" "$new_user" >/dev/null
    cp -a "$HTPASSWD" "$HTPASSWD.bak"
    cp -a "$CONFIG" "$CONFIG.bak"
    install -m 0640 "$tmp" "$HTPASSWD"
    rm -f "$tmp"
    sed -i "s/^OBSCURA_USER=.*/OBSCURA_USER=$new_user/" "$CONFIG"
    secure_htpasswd
    if nginx -t && systemctl reload nginx; then
      rm -f "$HTPASSWD.bak" "$CONFIG.bak"
      OBSCURA_USER="$new_user"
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
    validport "$new_port" || die "Port must be 49152-65535."
    if [[ "$new_port" != "$OBSCURA_PORT" ]] && ss -ltnH | awk -v p=":$new_port" '$4 ~ (p "$") {f=1} END{exit !f}'; then
      die "Port $new_port is already in use."
    fi
    cp -a "$NGINX_CONF" "$NGINX_CONF.bak"
    cp -a "$CONFIG" "$CONFIG.bak"
    sed -i -E "s/^[[:space:]]*listen[[:space:]]+[^;]+;/ listen 0.0.0.0:$new_port;/" "$NGINX_CONF"
    grep -q "listen 0.0.0.0:$new_port;" "$NGINX_CONF" || die "Could not update the Nginx listen directive."
    sed -i "s/^OBSCURA_PORT=.*/OBSCURA_PORT=$new_port/" "$CONFIG"
    if nginx -t && systemctl reload nginx; then
      rm -f "$NGINX_CONF.bak" "$CONFIG.bak" "$NODE_FILE"
      echo "Public port changed to $new_port."
      echo "Run 'sudo obscura-solverr.sh show-url' to regenerate the copyable API URL."
    else
      mv -f "$NGINX_CONF.bak" "$NGINX_CONF"
      mv -f "$CONFIG.bak" "$CONFIG"
      nginx -t && systemctl reload nginx || true
      die "Port change failed; previous configuration restored."
    fi
    ;;
  update)
    root; load
    [[ -x "$INSTALLER" ]] || die "Installer not found: $INSTALLER"
    echo "Reinstalling pinned $OBSCURA_VERSION. Enter the existing shared password when prompted."
    "$INSTALLER" "$OBSCURA_USER" "" "$OBSCURA_PORT"
    ;;
  uninstall)
    root
    read -r -p "Remove ObscuraSolverr, credentials and saved node URL? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || exit 0
    systemctl disable --now "$APP" 2>/dev/null || true
    rm -f "$UNIT" "$NGINX_CONF" "$HTPASSWD" "$CONFIG" "$ENVFILE" "$BIN"
    rm -f "$INSTALLER" "$MANAGER" "$LEGACY" "$BIN_LINK" "$NODE_FILE"
    rm -rf /usr/local/lib/obscura-solverr "$STATE"
    rmdir "$ETC" 2>/dev/null || true
    id "$APP_USER" >/dev/null 2>&1 && userdel "$APP_USER" || true
    getent group "$APP_GROUP" >/dev/null 2>&1 && groupdel "$APP_GROUP" || true
    systemctl daemon-reload
    nginx -t && systemctl reload nginx || true
    echo "Removed ObscuraSolverr. Nginx package and other Nginx sites were retained."
    ;;
  *) die "Unknown command: $cmd (run: sudo obscura-solverr.sh help)" ;;
esac
