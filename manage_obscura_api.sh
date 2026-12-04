#!/usr/bin/env bash
set -Eeuo pipefail
APP=obscura-solverr; ETC=/etc/obscura-solverr; CONFIG=$ETC/config; HTPASSWD=$ETC/htpasswd
NGINX_CONF=/etc/nginx/conf.d/obscura-solverr.conf
die(){ echo "[obscura-manage] ERROR: $*" >&2; exit 1; }
root(){ [[ $(id -u) -eq 0 ]] || die "Run with sudo."; }
load(){ [[ -r $CONFIG ]] || die "Not installed."; source "$CONFIG"; }
validport(){ [[ ${1:-} =~ ^[0-9]{5}$ ]] && (( $1 >= 49152 && $1 <= 65535 )); }
secure_htpasswd(){
  local u g
  u="$(nginx -T 2>/dev/null | awk '$1=="user"{gsub(/;/,"",$2);print $2;exit}')"
  if [[ -z "$u" ]]; then u="$(ps -eo user=,comm= | awk '$2=="nginx" && $1!="root"{print $1;exit}')"; fi
  if [[ -n "$u" ]] && id "$u" >/dev/null 2>&1; then
    g="$(id -gn "$u")"
    chown root:"$g" "$ETC" "$HTPASSWD"
    chmod 0750 "$ETC"
    chmod 0640 "$HTPASSWD"
  else
    chmod 0755 "$ETC"
    chmod 0644 "$HTPASSWD"
  fi
}
cmd=${1:-help}; shift || true
case "$cmd" in
 help|-h|--help) echo "status|start|stop|restart|logs|set-credentials USER [PASSWORD]|set-port PORT|update|uninstall [--yes]" ;;
 status) load; echo "Version: $OBSCURA_VERSION | User: $OBSCURA_USER | Port: $OBSCURA_PORT"; systemctl --no-pager status "$APP" || true; ss -ltnp | grep ":$OBSCURA_PORT" || true ;;
 start|stop|restart) root; systemctl "$cmd" "$APP"; [[ $cmd == stop ]] || systemctl reload nginx ;;
 logs) journalctl -u "$APP" -f ;;
 update) root; load; INSTALLER=/usr/local/lib/obscura-solverr/install_obscura_api.sh; [[ -x $INSTALLER ]] || die "Installer not found."; echo "Reinstalling pinned $OBSCURA_VERSION; enter the existing shared password to retain credentials."; "$INSTALLER" "$OBSCURA_USER" "" "$OBSCURA_PORT" ;;
 set-credentials)
  root; load; user=${1:-$OBSCURA_USER}; pass=${2:-}; [[ $user =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die "Invalid username."
  if [[ -z $pass ]]; then read -r -s -p "New password: " pass; echo; read -r -s -p "Confirm: " confirm; echo; [[ $pass == "$confirm" ]] || die "Passwords differ."; fi
  [[ -n $pass ]] || die "Empty password."; printf '%s\n' "$pass" | htpasswd -B -i -c "$HTPASSWD" "$user" >/dev/null; secure_htpasswd
  sed -i "s/^OBSCURA_USER=.*/OBSCURA_USER=$user/" "$CONFIG"; nginx -t && systemctl reload nginx; echo "Credentials updated." ;;
 set-port)
  root; load; port=${1:-}; validport "$port" || die "Port must be 49152-65535."
  if ss -ltnH | awk -v p=":$port" '$4 ~ (p "$") {f=1} END{exit !f}' && [[ $port != "$OBSCURA_PORT" ]]; then die "Port is in use."; fi
  sed -i -E "s/^[[:space:]]*listen[[:space:]]+[0-9]+;/ listen $port;/" "$NGINX_CONF"; nginx -t && systemctl reload nginx
  sed -i "s/^OBSCURA_PORT=.*/OBSCURA_PORT=$port/" "$CONFIG"; echo "Public port changed to $port." ;;
 uninstall)
  root; [[ ${1:-} == --yes ]] || { read -r -p "Remove ObscuraSolverr and its config? [y/N] " a; [[ $a =~ ^[Yy]$ ]] || exit 0; }
  systemctl disable --now "$APP" 2>/dev/null || true
  rm -f /etc/systemd/system/obscura-solverr.service "$NGINX_CONF" "$HTPASSWD" "$CONFIG" "$ETC/solverr.env" /usr/local/bin/obscura-solverr /usr/local/lib/obscura-solverr/install_obscura_api.sh "$0"
  rm -rf /usr/local/lib/obscura-solverr /var/lib/obscura-solverr; rmdir "$ETC" 2>/dev/null || true
  id obscura-solverr >/dev/null 2>&1 && userdel obscura-solverr || true; getent group obscura-solverr >/dev/null 2>&1 && groupdel obscura-solverr || true
  systemctl daemon-reload; nginx -t && systemctl reload nginx || true; echo "Removed ObscuraSolverr; Nginx and shared dependencies retained." ;;
 *) die "Unknown command: $cmd" ;;
esac
