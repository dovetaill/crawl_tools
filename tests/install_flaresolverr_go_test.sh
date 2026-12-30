#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bash -n "$ROOT/install_flaresolverr_go.sh"
bash -n "$ROOT/manage_flaresolverr_go.sh"
INSTALL_HELP="$(bash "$ROOT/install_flaresolverr_go.sh" --help)"
MANAGE_HELP="$(bash "$ROOT/manage_flaresolverr_go.sh" help)"
grep -q '52783' <<<"$INSTALL_HELP"
grep -q '49152-65535' <<<"$INSTALL_HELP"
grep -Fqx 'HEADLESS=true' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'EGRESS_GUARD=true' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'ALLOW_LOCAL_PROXIES=true' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'PROXY_URL=socks5://127.0.0.1:18190' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'BROWSER_POOL_SIZE=$FS_TUNE_POOL' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'MAX_MEMORY_MB=$FS_TUNE_MAXMEM_MB' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'MAX_TIMEOUT=90s' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'MAX_SESSIONS=$FS_TUNE_POOL' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'RATE_LIMIT_ENABLED=false' "$ROOT/install_flaresolverr_go.sh"
grep -q 'CLEARANCE_CACHE_ENABLED=true' "$ROOT/install_flaresolverr_go.sh"
grep -q 'CLEARANCE_TTL=25m' "$ROOT/install_flaresolverr_go.sh"
grep -q 'PROXY_STRATEGY=sticky-domain' "$ROOT/install_flaresolverr_go.sh"
grep -q 'TRUSTED_PROXIES=127.0.0.1/32' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'MemoryMax=${FS_TUNE_MEMMAX_MB}M' "$ROOT/install_flaresolverr_go.sh"
grep -Fqx 'TasksMax=$FS_TUNE_TASKS_MAX' "$ROOT/install_flaresolverr_go.sh"
! grep -Eq 'CPUQuota=|MemoryHigh=' "$ROOT/install_flaresolverr_go.sh" || exit 1
grep -q 'flaresolverr-go-watchdog.timer' "$ROOT/install_flaresolverr_go.sh"
grep -q 'flaresolverr-go-watchdog.timer' "$ROOT/manage_flaresolverr_go.sh"
grep -q 'listen 0.0.0.0:' "$ROOT/install_flaresolverr_go.sh"
grep -q 'auth_basic_user_file' "$ROOT/install_flaresolverr_go.sh"
grep -q 'sha256sum -c' "$ROOT/install_flaresolverr_go.sh"
grep -q 'Xvfb' "$ROOT/install_flaresolverr_go.sh"
grep -q 'install -d -m 0755 /usr/local/libexec' "$ROOT/install_flaresolverr_go.sh"
grep -q 'test-target' <<<"$MANAGE_HELP"
grep -q 'set-port' <<<"$MANAGE_HELP"
grep -Fq 'set-pool <1-16|auto>' <<<"$MANAGE_HELP"
grep -q 'set-credentials' <<<"$MANAGE_HELP"
grep -q 'refresh-scripts' <<<"$MANAGE_HELP"
grep -q 'apply-tuning' <<<"$MANAGE_HELP"
! grep -qi 'obscura' "$ROOT/install_flaresolverr_go.sh"
! grep -qi 'obscura' "$ROOT/manage_flaresolverr_go.sh"
# One release everywhere: installer, manager, patch and build script agree on version and checksums.
FS_RELEASE="$(sed -n 's/^FS_RELEASE="\(v[0-9.]*-p[0-9]*\)"$/\1/p' "$ROOT/install_flaresolverr_go.sh")"
[[ -n "$FS_RELEASE" ]]
grep -q "^VERSION=\"$FS_RELEASE\" " "$ROOT/manage_flaresolverr_go.sh"
pins(){ grep -E '^SHA_(AMD64|ARM64)="[0-9a-f]{64}"$' "$1"; }
[[ "$(pins "$ROOT/install_flaresolverr_go.sh" | wc -l)" == 2 ]]
[[ "$(pins "$ROOT/install_flaresolverr_go.sh")" == "$(pins "$ROOT/manage_flaresolverr_go.sh")" ]]
[[ -s "$ROOT/patches/flaresolverr-go/$FS_RELEASE.patch" ]]
bash -n "$ROOT/build_flaresolverr_go.sh"
for f in install_flaresolverr_go.sh manage_flaresolverr_go.sh; do
  grep -Fq 'https://github.com/dovetaill/crawl_tools/releases/download/flaresolverr-go-$' "$ROOT/$f"
  ! grep -Fq 'Rorqualx/flaresolverr-go/releases' "$ROOT/$f" || exit 1
done
# Regression: the distribution VERSION from /etc/os-release must not overwrite our release.
grep -Fxq 'FS_VERSION=$FS_RELEASE' "$ROOT/install_flaresolverr_go.sh"
! grep -Eq '^VERSION=' "$ROOT/install_flaresolverr_go.sh" || exit 1

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# Check the exact function source before exercising both scripts' sizing rules.
unset FS_POOL_SIZE
tuning="$(sed -n '/^compute_tuning(){/,/^}/p' "$ROOT/install_flaresolverr_go.sh")"
[[ -n "$tuning" && "$tuning" == "$(sed -n '/^compute_tuning(){/,/^}/p' "$ROOT/manage_flaresolverr_go.sh")" ]]
(
  eval "$(grep '^die(){' "$ROOT/install_flaresolverr_go.sh")"
  eval "$tuning"
  FS_PROC_MEMINFO="$T/meminfo"
  while read -r kb cpus pool memmax maxmem tasks; do
    printf 'MemTotal: %s kB\n' "$kb" > "$FS_PROC_MEMINFO"
    FS_NPROC="$cpus" compute_tuning
    [[ "$FS_TUNE_POOL" == "$pool" && "$FS_TUNE_MEMMAX_MB" == "$memmax" &&
       "$FS_TUNE_MAXMEM_MB" == "$maxmem" && "$FS_TUNE_TASKS_MAX" == "$tasks" ]]
  done <<'EOF'
951296   1 1 800   700   1024
987136   2 1 850   750   1024
2021376  2 1 1550  1200  1024
3996672  2 2 3500  3150  1536
11184128 6 6 10500 10150 3584
16345088 8 8 15550 15200 4608
32768000 8 8 31600 16384 4608
EOF
  # The override can lower or exceed the CPU cap without changing memory limits.
  while read -r override pool tasks; do
    FS_POOL_SIZE="$override" FS_NPROC=8 compute_tuning
    [[ "$FS_TUNE_POOL" == "$pool" && "$FS_TUNE_TASKS_MAX" == "$tasks" &&
       "$FS_TUNE_MEMMAX_MB" == 31600 && "$FS_TUNE_MAXMEM_MB" == 16384 ]]
  done <<'EOF'
1   1  1024
3   3  2048
10  10 5632
016 16 8704
EOF
  for invalid in 0 17 abc; do
    if (FS_POOL_SIZE="$invalid" FS_NPROC=8 compute_tuning) 2>"$T/stderr"; then exit 1; fi
    grep -Fq "Invalid pool size (1-16): $invalid" "$T/stderr"
  done
  if (FS_NPROC=0 compute_tuning) 2>"$T/stderr"; then exit 1; fi
  grep -Fq 'Invalid CPU count' "$T/stderr"
  if (FS_PROC_MEMINFO="$T/missing" FS_NPROC=1 compute_tuning) 2>"$T/stderr"; then exit 1; fi
  grep -Fq 'Cannot read total memory' "$T/stderr"
  echo 'MemTotal: invalid kB' > "$FS_PROC_MEMINFO"
  if (FS_NPROC=1 compute_tuning) 2>"$T/stderr"; then exit 1; fi
  grep -Fq 'Invalid total memory' "$T/stderr"
)

# API credentials reach curl through a config file; quotes and backslashes must survive.
auth_fn="$(sed -n '/^make_curl_auth(){/,/^}/p' "$ROOT/install_flaresolverr_go.sh")"
[[ -n "$auth_fn" && "$auth_fn" == "$(sed -n '/^make_curl_auth(){/,/^}/p' "$ROOT/manage_flaresolverr_go.sh")" ]]
(eval "$auth_fn"; make_curl_auth "$T/auth" niuniu 'a"b\c d')
[[ "$(<"$T/auth")" == 'user = "niuniu:a\"b\\c d"' && "$(stat -c %a "$T/auth")" == 600 ]]

# Watchdog: installer and manager must write identical files; exercise the script with PATH stubs.
heredoc(){
  awk -v start="cat > \"\$$2\" <<'EOF'" '{l=$0; sub(/^[ \t]+/, "", l)} l==start{f=1; next} f&&$0=="EOF"{exit} f' "$1"
}
for var in WATCHDOG WATCHDOG_SERVICE WATCHDOG_TIMER CTL CTL_SERVICE; do
  body="$(heredoc "$ROOT/install_flaresolverr_go.sh" "$var")"
  [[ -n "$body" && "$body" == "$(heredoc "$ROOT/manage_flaresolverr_go.sh" "$var")" ]]
done
for f in install_flaresolverr_go.sh manage_flaresolverr_go.sh; do
  ctl_service="$(heredoc "$ROOT/$f" CTL_SERVICE)"
  grep -Fqx 'Before=flaresolverr-go.service' <<<"$ctl_service"
  grep -Fqx 'Type=notify' <<<"$ctl_service"
  grep -Fqx 'LimitNOFILE=65535' <<<"$ctl_service"
  node="$(sed -n '/^    location \/_node\/ {/,/^    }/p' "$ROOT/$f")"
  grep -Fq 'proxy_pass http://127.0.0.1:8192/;' <<<"$node"
  grep -Fq 'proxy_send_timeout 650s;' <<<"$node"
  grep -Fq 'proxy_read_timeout 650s;' <<<"$node"
done
heredoc "$ROOT/install_flaresolverr_go.sh" WATCHDOG > "$T/watchdog"
chmod 0755 "$T/watchdog"
bash -n "$T/watchdog"
mkdir "$T/bin"
cat > "$T/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_LOG"
[[ "$1" != "is-active" ]] || exit "$STUB_ACTIVE_RC"
EOF
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_LOG"
case "$2" in
  */install_flaresolverr_go.sh) cp "$ROOT/install_flaresolverr_go.sh" "$4"; exit ;;
  */manage_flaresolverr_go.sh)
    # Serve a new pin with a stubbed binary download.
    sed -e 's/^VERSION=.*/VERSION="vTest"/' \
        -e '/^download_binary(){ #/,/^}/c download_binary(){ echo "download $VERSION" >> "$STUB_LOG"; echo "binary $VERSION" > "$BIN.new"; }' "$T/MANAGER" > "$4"
    exit ;;
esac
[[ -n "$STUB_HEALTH" ]] || exit 7
printf '%s\n' "$STUB_HEALTH"
EOF
cat > "$T/bin/date" <<'EOF'
#!/usr/bin/env bash
echo "$STUB_NOW"
EOF
cat > "$T/bin/pkill" <<'EOF'
#!/usr/bin/env bash
echo "pkill $*" >> "$STUB_LOG"
exit "${STUB_PKILL_RC:-0}"
EOF
chmod 0755 "$T/bin/systemctl" "$T/bin/curl" "$T/bin/date" "$T/bin/pkill"
: > "$T/calls"
run_watchdog(){ # ACTIVE_RC NOW HEALTH_JSON
  STUB_ACTIVE_RC="$1" STUB_NOW="$2" STUB_HEALTH="$3" STUB_LOG="$T/calls" \
    FS_WATCHDOG_STATE="$T/state" PATH="$T/bin:$PATH" "$T/watchdog" 2>>"$T/stderr"
}
assert_no_kill(){ ! grep -Eq '^(pkill|systemctl restart)' "$T/calls"; }
OK='{"status":"ok","pool":{"available":1,"acquired":3,"released":3}}'
BUSY_A='{"status":"ok","pool":{"available":0,"acquired":10,"released":9}}'
BUSY_B='{"status":"ok","pool":{"available":0,"acquired":11,"released":10}}'

# 1. available=1 clears state, no signal/restart.
echo 'busy:1/0 1' > "$T/state"
run_watchdog 0 1000 "$OK"
[[ ! -e "$T/state" ]]
assert_no_kill

# 2. Inactive service clears state, exits 0, no signal.
echo 'busy:1/0 1' > "$T/state"
run_watchdog 3 1000 "$OK"
[[ ! -e "$T/state" ]]
assert_no_kill

# 3. available=0: arm at 1000, hold at 1239, reset on counter progress at 1250, fire at 1490.
run_watchdog 0 1000 "$BUSY_A"
[[ "$(<"$T/state")" == "busy:10/9 1000" ]]
run_watchdog 0 1239 "$BUSY_A"
[[ "$(<"$T/state")" == "busy:10/9 1000" ]]
assert_no_kill
run_watchdog 0 1250 "$BUSY_B"
[[ "$(<"$T/state")" == "busy:11/10 1250" ]]
assert_no_kill
run_watchdog 0 1490 "$BUSY_B"
[[ ! -e "$T/state" ]]
grep -Fqx 'pkill -QUIT -u flaresolverr-go -f ^/usr/local/bin/flaresolverr-go$' "$T/calls"
! grep -q '^systemctl restart' "$T/calls" || exit 1
grep -Fq 'stuck (busy:11/10) for 240s' "$T/stderr"

# 4. Unreachable /health (down): arm at 2000, hold at 2239, fire at 2240; pkill fails -> systemctl restart fallback.
: > "$T/calls"
run_watchdog 0 2000 ""
[[ "$(<"$T/state")" == "down 2000" ]]
run_watchdog 0 2239 ""
[[ "$(<"$T/state")" == "down 2000" ]]
assert_no_kill
STUB_PKILL_RC=1 run_watchdog 0 2240 ""
[[ ! -e "$T/state" ]]
grep -Fqx 'pkill -QUIT -u flaresolverr-go -f ^/usr/local/bin/flaresolverr-go$' "$T/calls"
grep -Fqx 'systemctl restart flaresolverr-go' "$T/calls"
grep -Fq 'stuck (down) for 240s' "$T/stderr"

# Run the manager against a legacy installation with all paths redirected into $T.
(
  export ROOT T TMPDIR="$T" PATH="$T/bin:$PATH" STUB_LOG="$T/calls" STUB_ACTIVE_RC=0 STUB_HEALTH="$OK"
  export FS_PROC_MEMINFO="$T/meminfo" FS_NPROC=2 FS_REAL_CHROMIUM_BIN="$T/chromium" FS_REAL_CHROME_BIN="$T/chrome"
  sed -E -e 's@^([A-Z_]+)="(/|\$ETC/).*"$@\1="$T/\1"@' \
         -e 's@/dev/null@"$T/stderr"@g' "$ROOT/manage_flaresolverr_go.sh" > "$T/MANAGER"
  printf '#!/usr/bin/env bash\necho 0\n' > "$T/bin/id"
  for cmd in nginx systemd-run ss; do
    cat > "$T/bin/$cmd" <<'EOF'
#!/usr/bin/env bash
echo "${0##*/} $*" >> "$STUB_LOG"
EOF
  done
  touch "$T/chromium" "$T/chrome"
  chmod 0755 "$T/MANAGER" "$T/bin/id" "$T/bin/nginx" "$T/bin/systemd-run" "$T/bin/ss" "$T/chromium" "$T/chrome"
  echo 'MemTotal: 3996672 kB' > "$FS_PROC_MEMINFO"
  printf 'FS_USER=niuniu\nFS_PORT=52783\nFS_VERSION=v0.10.0\n' > "$T/CONFIG"
  cat > "$T/ENVFILE" <<'EOF'
HEADLESS=false
BROWSER_PATH=/usr/bin/chromium
BROWSER_POOL_SIZE=1
MAX_MEMORY_MB=1200
MAX_SESSIONS=1
RATE_LIMIT_ENABLED=true
RATE_LIMIT_RPM=300
EOF
  cat > "$T/UNIT" <<'EOF'
[Unit]
Description=FlareSolverr-Go API service
[Service]
CPUQuota=100%
MemoryMax=850M
MemoryHigh=700M
[Install]
WantedBy=multi-user.target
EOF
  : > "$T/NGINX_CONF"
  echo 'old control daemon' > "$T/CTL"
  : > "$T/CTL_SERVICE"
  : > "$STUB_LOG"
  "$T/MANAGER" apply-tuning
  for kv in HEADLESS=true EGRESS_GUARD=true ALLOW_LOCAL_PROXIES=true "BROWSER_PATH=$T/chromium" BROWSER_POOL_SIZE=2 \
            MAX_MEMORY_MB=3150 MAX_SESSIONS=2 MAX_TIMEOUT=90s RATE_LIMIT_ENABLED=false RATE_LIMIT_RPM=300; do
    grep -Fqx "$kv" "$T/ENVFILE"
  done
  service="$(sed -n '/^\[Service\]$/,/^\[/p' "$T/UNIT")"
  grep -Fqx 'TasksMax=1536' <<<"$service"
  grep -Fqx 'MemoryMax=3500M' <<<"$service"
  ! grep -Eq '^(CPUQuota|MemoryHigh)=' "$T/UNIT" || exit 1
  [[ -e "$T/CTL_PENDING" ]]
  ! grep -q '^PROXY_URL=' "$T/ENVFILE" || exit 1
  deferred="systemd-run --quiet --collect --on-active=45s --timer-property=AccuracySec=1s /bin/sh -c \"\$2\" wait-idle 60; systemctl restart flaresolverr-go-ctl.service && rm -f \"\$1\" && exec env FS_KEEP_CONFIG=\"\$3\" \"\$2\" apply-tuning _ $T/CTL_PENDING $T/MANAGER 0"
  diff -u - "$STUB_LOG" <<EOF
systemctl daemon-reload
systemctl enable --now flaresolverr-go-watchdog.timer
systemctl is-active --quiet flaresolverr-go-ctl.service
systemctl enable flaresolverr-go-ctl.service
nginx -t
systemctl reload nginx
systemctl restart flaresolverr-go
curl -fsS --max-time 4 http://127.0.0.1:8191/health
$deferred
EOF

  # The files now match, but the old daemon is still serving the update.
  : > "$STUB_LOG"
  "$T/MANAGER" apply-tuning
  [[ -e "$T/CTL_PENDING" ]]
  ! grep -q '^PROXY_URL=' "$T/ENVFILE" || exit 1
  ! grep -Eq '^systemctl (start|restart) ' "$STUB_LOG" || exit 1
  grep -Fqx "$deferred" "$STUB_LOG"

  # The timer clears the marker only after the new daemon reports ready.
  rm -f "$T/CTL_PENDING"
  : > "$STUB_LOG"
  "$T/MANAGER" apply-tuning
  [[ ! -e "$T/CTL_PENDING" ]]
  grep -Fqx 'PROXY_URL=socks5://127.0.0.1:18190' "$T/ENVFILE"
  [[ "$(grep -E '^(systemctl (start|restart) |systemd-run )' "$STUB_LOG")" == 'systemctl restart flaresolverr-go' ]]

  # A legacy /_node/ location is upgraded once, without restarting healthy services.
  tuned_nginx="$(<"$T/NGINX_CONF")"
  sed -i '/^    location \/_node\/ {/,/^    }/s/650s;/200s;/' "$T/NGINX_CONF"
  grep -Fq 'proxy_send_timeout 200s;' "$T/NGINX_CONF"
  grep -Fq 'proxy_read_timeout 200s;' "$T/NGINX_CONF"
  : > "$STUB_LOG"
  "$T/MANAGER" apply-tuning
  [[ "$(<"$T/NGINX_CONF")" == "$tuned_nginx" ]]
  [[ "$(grep -Fxc 'systemctl reload nginx' "$STUB_LOG")" == 1 ]]
  ! grep -Eq '^(systemctl (start|restart) |systemd-run )' "$STUB_LOG" || exit 1
  : > "$STUB_LOG"
  "$T/MANAGER" apply-tuning
  ! grep -Eq '^(nginx -t|systemctl (start|restart|reload) |systemd-run )' "$STUB_LOG" || exit 1

  # Persist one decimal override, reapply it without restarting, then restore auto.
  chmod 0600 "$T/CONFIG"
  config_meta="$(stat -c '%u:%g:%a' "$T/CONFIG")"
  original_config="$(<"$T/CONFIG")"
  "$T/MANAGER" set-pool 3
  grep -Fqx 'FS_POOL_SIZE=3' "$T/CONFIG"
  grep -Fqx 'BROWSER_POOL_SIZE=3' "$T/ENVFILE"
  grep -Fqx 'MAX_SESSIONS=3' "$T/ENVFILE"
  grep -Fqx 'TasksMax=2048' "$T/UNIT"
  "$T/MANAGER" set-pool 010
  [[ "$(grep '^FS_POOL_SIZE=' "$T/CONFIG")" == FS_POOL_SIZE=10 ]]
  [[ "$(stat -c '%u:%g:%a' "$T/CONFIG")" == "$config_meta" ]]
  [[ "$("$T/MANAGER" status)" == *' | Pool override: 10'* ]]
  grep -Fqx 'BROWSER_POOL_SIZE=10' "$T/ENVFILE"
  grep -Fqx 'MAX_SESSIONS=10' "$T/ENVFILE"
  grep -Fqx 'TasksMax=5632' "$T/UNIT"
  : > "$STUB_LOG"
  for invalid in 0 17 abc ""; do
    if "$T/MANAGER" set-pool "$invalid" 2>"$T/stderr"; then exit 1; fi
    grep -Fq 'Usage: sudo flaresolverr-go.sh set-pool <1-16|auto>' "$T/stderr"
  done
  [[ ! -s "$STUB_LOG" && "$(grep '^FS_POOL_SIZE=' "$T/CONFIG")" == FS_POOL_SIZE=10 ]]
  "$T/MANAGER" apply-tuning
  ! grep -Eq '^(systemctl (start|restart) |systemd-run )' "$STUB_LOG" || exit 1
  FS_POOL_SIZE=10 "$T/MANAGER" set-pool auto
  [[ "$(<"$T/CONFIG")" == "$original_config" ]]
  [[ "$(stat -c '%u:%g:%a' "$T/CONFIG")" == "$config_meta" ]]
  [[ "$("$T/MANAGER" status)" == *' | Pool override: auto'* ]]
  grep -Fqx 'BROWSER_POOL_SIZE=2' "$T/ENVFILE"
  grep -Fqx 'MAX_SESSIONS=2' "$T/ENVFILE"
  grep -Fqx 'TasksMax=1536' "$T/UNIT"

  # An update backs up, waits for an idle pool, restarts once and keeps settings the node already has.
  echo 'binary v0.10.0' > "$T/BIN"
  sed -i 's/^BROWSER_POOL_SIZE=.*/BROWSER_POOL_SIZE=20/' "$T/ENVFILE"
  sed -i 's/^MemoryMax=.*/MemoryMax=1234M/' "$T/UNIT"
  sed -i '/^MAX_TIMEOUT=/d' "$T/ENVFILE"
  : > "$STUB_LOG"
  STUB_NOW=20260101-000000 "$T/MANAGER" update
  grep -Fqx 'FS_VERSION=vTest' "$T/CONFIG"
  [[ "$(<"$T/BIN")" == 'binary vTest' && ! -e "$T/BIN.new" ]]
  grep -Fqx 'BROWSER_POOL_SIZE=20' "$T/ENVFILE"
  grep -Fqx 'MAX_TIMEOUT=90s' "$T/ENVFILE"
  grep -Fqx 'MemoryMax=1234M' "$T/UNIT"
  [[ "$(<"$T/BACKUPS/20260101-000000-0.10.0/flaresolverr-go")" == 'binary v0.10.0' ]]
  [[ "$(grep -E '^(download |systemctl restart |systemd-run |curl -fsS )' "$STUB_LOG")" == 'download vTest
curl -fsS --max-time 4 http://127.0.0.1:8191/health
curl -fsS --max-time 4 http://127.0.0.1:8191/health
systemctl restart flaresolverr-go
curl -fsS --max-time 4 http://127.0.0.1:8191/health' ]]
  if STUB_HEALTH="$BUSY_A" "$T/MANAGER" wait-idle 1; then exit 1; fi

  # Updating again adds no backup; rollback restores the old binary.
  STUB_NOW=20260101-000001 "$T/MANAGER" update
  [[ "$(ls "$T/BACKUPS")" == 20260101-000000-0.10.0 ]]
  "$T/MANAGER" rollback
  [[ "$(<"$T/BIN")" == 'binary v0.10.0' ]]
  grep -Fqx 'FS_VERSION=v0.10.0' "$T/CONFIG"

  # A version that does not start is replaced by the backup, and the update reports failure.
  cp "$T/bin/systemctl" "$T/systemctl.orig"
  sed -i '2a [[ "$*" != "restart flaresolverr-go" || "$(<"$T/BIN")" != "binary vTest" ]] || exit 1' "$T/bin/systemctl"
  if STUB_NOW=20260101-000002 "$T/MANAGER" update 2>"$T/stderr"; then exit 1; fi
  grep -Fq 'Update failed; restored the previous version' "$T/stderr"
  [[ "$(<"$T/BIN")" == 'binary v0.10.0' ]]
  grep -Fqx 'FS_VERSION=v0.10.0' "$T/CONFIG"
  mv "$T/systemctl.orig" "$T/bin/systemctl"
  "$T/MANAGER" apply-tuning
  grep -Fqx 'BROWSER_POOL_SIZE=2' "$T/ENVFILE"
  grep -Fqx 'MemoryMax=3500M' "$T/UNIT"

  # Preserve an existing proxy while pending. An inactive daemon starts immediately.
  sed -i 's|^PROXY_URL=.*|PROXY_URL=http://proxy.test:8080|' "$T/ENVFILE"
  echo 'old control daemon' > "$T/CTL"
  : > "$STUB_LOG"
  "$T/MANAGER" apply-tuning
  [[ -e "$T/CTL_PENDING" && "$(grep '^PROXY_URL=' "$T/ENVFILE")" == 'PROXY_URL=http://proxy.test:8080' ]]
  grep -Fqx "$deferred" "$STUB_LOG"
  ! grep -Eq '^systemctl (start|restart) ' "$STUB_LOG" || exit 1

  sed -i 's|^BROWSER_PATH=.*|BROWSER_PATH=/usr/bin/google-chrome-stable|' "$T/ENVFILE"
  : > "$STUB_LOG"
  STUB_ACTIVE_RC=3 "$T/MANAGER" apply-tuning
  grep -Fqx "BROWSER_PATH=$T/chrome" "$T/ENVFILE"
  [[ ! -e "$T/CTL_PENDING" && "$(grep '^PROXY_URL=' "$T/ENVFILE")" == 'PROXY_URL=socks5://127.0.0.1:18190' ]]
  grep -Fqx 'systemctl start flaresolverr-go-ctl.service' "$STUB_LOG"
  ! grep -Eq '^(systemctl restart flaresolverr-go-ctl|systemd-run )' "$STUB_LOG" || exit 1
)

# Control daemon: run the extracted CTL against mock /proc files, node.conf, /health server and stubs.
heredoc "$ROOT/install_flaresolverr_go.sh" CTL > "$T/ctl"
chmod 0755 "$T/ctl"
grep -Fq '("127.0.0.1", int(os.environ.get("FS_CTL_PORT", "8192")))' "$T/ctl"
mkdir "$T/ctlbin"
cat > "$T/ctlbin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_LOG"
case "$1" in
  is-active) echo active ;;
  show) echo 1 ;;
  restart) sleep 0.4 ;;
esac
EOF
cat > "$T/manager" <<'EOF'
#!/usr/bin/env bash
echo "manager $*" >> "$STUB_LOG"
EOF
chmod 0755 "$T/ctlbin/systemctl" "$T/manager"
cat > "$T/health.py" <<'EOF'
import json, socket, sys, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
BODY = json.dumps({"status": "ok", "version": "0.11.1", "pool": {"size": 1, "available": 1, "acquired": 3, "released": 3, "recycled": 0, "errors": 0}}).encode()
class Health(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(BODY)))
        self.end_headers()
        self.wfile.write(BODY)
    def log_message(self, *args):
        pass

def serve_upstream():
    while True:
        client, _ = upstream.accept()
        with client, client.makefile("rb") as request:
            client.sendall(b"reply:" + request.read())

upstream = socket.socket()
upstream.bind(("127.0.0.1", int(sys.argv[2])))
upstream.listen()
threading.Thread(target=serve_upstream, daemon=True).start()
with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
    notify.bind(sys.argv[3])
    notify.settimeout(5)
    assert notify.recv(128) == b"READY=1"
HTTPServer(("127.0.0.1", int(sys.argv[1])), Health).serve_forever()
EOF
printf 'MemTotal:        2097152 kB\nMemFree:          262144 kB\nMemAvailable:    1048576 kB\nSwapTotal:       1048576 kB\nSwapFree:         524288 kB\n' > "$T/meminfo"
echo '0.42 0.30 0.20 1/123 4567' > "$T/loadavg"
printf 'FS_USER=niuniu\nFS_PORT=52783\nFS_VERSION=v0.10.0\n' > "$T/node.conf"
: > "$T/ctl-calls"
read -r CTL_PORT HEALTH_PORT UPSTREAM_PORT DIRECT_PORT < <(python3 -c '
import socket
sockets = [socket.socket() for _ in range(4)]
for s in sockets:
    s.bind(("127.0.0.1", 0))
print(*(s.getsockname()[1] for s in sockets))')
echo "PROXY_URL=socks5://127.0.0.1:$CTL_PORT" > "$T/flaresolverr.env"
python3 "$T/health.py" "$HEALTH_PORT" "$UPSTREAM_PORT" "$T/notify.sock" &
HEALTH_PID=$!
for _ in $(seq 1 50); do [[ -S "$T/notify.sock" ]] && break; sleep 0.1; done
FS_CTL_PORT="$CTL_PORT" FS_PROC_MEMINFO="$T/meminfo" FS_PROC_LOADAVG="$T/loadavg" FS_NODE_CONF="$T/node.conf" \
  FS_DIRECT_PORT="$DIRECT_PORT" FS_ENV_FILE="$T/flaresolverr.env" NOTIFY_SOCKET="$T/notify.sock" \
  FS_RELAY_PORT=0 FS_TEST_UPSTREAM="127.0.0.1:$UPSTREAM_PORT" \
  FS_INTERNAL_HEALTH_URL="http://127.0.0.1:$HEALTH_PORT/health" FS_WATCHDOG_STATE="$T/ctl-state" \
  FS_MANAGER_BIN="$T/manager" FS_HEALTH_WAIT_SECS=5 STUB_LOG="$T/ctl-calls" PATH="$T/ctlbin:$PATH" \
  python3 - "$T/ctl" 2>"$T/ctl-stderr" <<'PY' &
import runpy, socket, sys

# Give localhost a deterministic IPv4 answer, and test a forbidden fifth answer separately.
resolve = socket.getaddrinfo
def getaddrinfo(host, port, *args):
    if host == "localhost":
        return resolve("127.0.0.1", port, *args)
    if host == "mixed.test":
        return resolve("127.0.0.1", port, *args) * 4 + resolve("::1", port, *args)
    if host == "missing.test":
        raise socket.gaierror(socket.EAI_NONAME, "no such host")
    return resolve(host, port, *args)

socket.getaddrinfo = getaddrinfo
runpy.run_path(sys.argv[1], run_name="__main__")
PY
CTL_PID=$!
trap 'set +e; kill "$CTL_PID" "$HEALTH_PID" 2>/dev/null; wait "$CTL_PID" "$HEALTH_PID" 2>/dev/null; rm -rf "$T"' EXIT
wait_http(){ for _ in $(seq 1 50); do curl -s -o /dev/null "$1" && return 0; sleep 0.1; done; return 1; }
wait_http "http://127.0.0.1:$HEALTH_PORT/health"
wait_http "http://127.0.0.1:$CTL_PORT/status"
ctl_req(){ curl -sS -X "$1" -o "$T/body" -w '%{http_code}' "http://127.0.0.1:$CTL_PORT$2" "${@:3}"; }

[[ "$(ctl_req GET /status)" == 200 ]]
python3 - "$T" "$CTL_PORT" "$UPSTREAM_PORT" "$HEALTH_PORT" "$DIRECT_PORT" <<'PY'
import errno, http.client, json, os, socket, subprocess, sys, uuid
from pathlib import Path
from urllib.parse import urlsplit

root = Path(sys.argv[1])
ctl_port, upstream_port, health_port, direct_port = map(int, sys.argv[2:])
for http_bind, direct_bind in ((0, direct_port), (ctl_port, 0)):
    env = dict(os.environ, FS_CTL_PORT=str(http_bind), FS_DIRECT_PORT=str(direct_bind), NOTIFY_SOCKET="")
    failed = subprocess.run([root / "ctl"], env=env, capture_output=True, text=True, timeout=5)
    assert failed.returncode != 0 and f"[Errno {errno.EADDRINUSE}]" in failed.stderr, failed

d = json.loads((root / "body").read_text(encoding="utf-8"))
uptime = d.pop("uptime_secs")
assert isinstance(uptime, int) and uptime > 0, uptime
epoch = d.pop("meter_epoch")
assert uuid.UUID(epoch).version == 4, epoch
assert d == {"ok": True, "version": "v0.11.1", "service_state": "active", "watchdog_state": "active",
             "load_1m": 0.42, "mem_total_mb": 2048, "mem_avail_mb": 1024, "swap_total_mb": 1024, "swap_used_mb": 512,
             "proxy_traffic": [],
             "pool": {"size": 1, "available": 1, "acquired": 3, "released": 3, "recycled": 0, "errors": 0}}, d

def ctl(path, body=None, expected=200):
    conn = http.client.HTTPConnection("127.0.0.1", ctl_port, timeout=5)
    if isinstance(body, dict):
        body = json.dumps(body)
    conn.request("GET" if body is None else "POST", path, body)
    resp = conn.getresponse()
    data = json.load(resp)
    conn.close()
    assert resp.status == expected, (resp.status, data)
    if expected == 200:
        assert data["ok"] is True and data["meter_epoch"] == epoch, data
    else:
        assert data["ok"] is False and data["error"], data
    return data

def check_meters(tx, rx, traffic):
    status = ctl("/status")
    assert (status["direct_tx_bytes"], status["direct_rx_bytes"]) == (tx, rx), status
    assert status["proxy_traffic"] == traffic, status

envfile = root / "flaresolverr.env"
envfile.write_text(f"PROXY_URL=socks5://127.0.0.1:{direct_port}\n", encoding="utf-8")
check_meters(0, 0, [])

proxy = {"proxy_id": 42, "subscription_id": 7, "endpoint": f"http://127.0.0.1:{upstream_port}"}
for invalid in (b"", b"{", b"[]", dict(proxy, proxy_id=0), dict(proxy, proxy_id=True),
                dict(proxy, subscription_id=False), dict(proxy, endpoint="http://user:pass@host:80"),
                dict(proxy, endpoint="https://host:443")):
    ctl("/relay", invalid, 400)

first = ctl("/relay", proxy)
local = urlsplit(first["local_url"])
assert local.scheme == "http" and local.hostname == "127.1.1.43" and local.port, first
assert first["tx_bytes"] == first["rx_bytes"] == 0, first
request = b"relay request\x00" * 3000
reply = b"reply:" + request
with socket.create_connection((local.hostname, local.port), timeout=5) as sock:
    sock.sendall(request)
    sock.shutdown(socket.SHUT_WR)
    with sock.makefile("rb") as stream:
        assert stream.read() == reply
counts = {"tx_bytes": len(request), "rx_bytes": len(reply)}
assert ctl("/relay", proxy) == {**first, **counts}
traffic = [{"proxy_id": 42, "subscription_id": 7, **counts}]
check_meters(0, 0, traffic)

direct = ("127.0.0.1", direct_port)
with socket.create_connection(direct, timeout=5) as sock, sock.makefile("rb") as stream:
    sock.sendall(b"\x05\x01\x02")
    assert stream.read() == b"\x05\xff"

def socks5(request, code, payload=b""):
    with socket.create_connection(direct, timeout=5) as sock, sock.makefile("rb") as stream:
        sock.sendall(b"\x05\x02\x02\x00")
        assert stream.read(2) == b"\x05\x00"
        sock.sendall(request)
        reply = stream.read(10)
        assert reply == bytes([5, code, 0, 1, 0, 0, 0, 0, 0, 0]), reply
        if code:
            assert stream.read() == b""
            return
        sock.sendall(payload)
        sock.shutdown(socket.SHUT_WR)
        assert stream.read() == b"reply:" + payload

ipv4 = b"\x05\x01\x00\x01" + socket.inet_pton(socket.AF_INET, "127.0.0.1")
ipv6 = b"\x05\x01\x00\x04" + socket.inet_pton(socket.AF_INET6, "::1")
domain = b"\x05\x01\x00\x03"
port = upstream_port.to_bytes(2, "big")
socks5(b"\x05\x02\x00\x01", 0x07)
socks5(b"\x05\x01\x00\x09", 0x08)
socks5(ipv4 + b"\x00\x00", 0x01)
socks5(ipv4 + health_port.to_bytes(2, "big"), 0x02)
socks5(ipv6 + port, 0x02)
socks5(domain + b"\x0amixed.test" + port, 0x02)
socks5(domain + b"\x0cmissing.test" + port, 0x04)
check_meters(0, 0, traffic)

tx = rx = 0
for target, payload in ((ipv4, b"direct\x00" * 6000), (domain + b"\x09localhost", b"via domain")):
    socks5(target + port, 0x00, payload)
    tx += len(payload)
    rx += len(b"reply:" + payload)
    check_meters(tx, rx, traffic)
assert ctl("/relay", proxy) == {**first, **counts}

blocked = ctl("/relay", {"proxy_id": 43, "endpoint": f"http://127.0.0.1:{health_port}"})
local = urlsplit(blocked["local_url"])
assert local.hostname == "127.1.1.44", blocked
with socket.create_connection((local.hostname, local.port), timeout=5) as sock:
    try:
        sock.sendall(b"GET /health HTTP/1.0\r\n\r\n")
        received = sock.recv(1)
    except (ConnectionResetError, BrokenPipeError):
        # Closing a socket with unread request data can reset the connection.
        received = b""
    assert received == b"", received
traffic.append({"proxy_id": 43, "subscription_id": None, "tx_bytes": 0, "rx_bytes": 0})
check_meters(tx, rx, traffic)
envfile.write_text(f"#PROXY_URL=socks5://127.0.0.1:{direct_port}\n", encoding="utf-8")
status = ctl("/status")
assert "direct_tx_bytes" not in status and "direct_rx_bytes" not in status, status
PY
[[ "$(ctl_req GET /relay)" == 405 ]]
[[ "$(ctl_req POST /relay)" == 400 ]]
[[ "$(ctl_req POST /relay -H 'Content-Length: 65537')" == 400 ]]
echo 'busy:1/0 1' > "$T/ctl-state"
[[ "$(ctl_req POST /restart)" == 200 ]]
[[ ! -e "$T/ctl-state" ]]
grep -Fqx 'systemctl restart flaresolverr-go' "$T/ctl-calls"
grep -Fq '"service_state": "active"' "$T/body"
[[ "$(ctl_req POST /update)" == 200 ]]
grep -Fqx 'manager update' "$T/ctl-calls"
[[ "$(ctl_req GET /restart)" == 405 ]]
grep -Fq '"method not allowed"' "$T/body"
[[ "$(ctl_req GET /unknown)" == 404 ]]
grep -Fq '"not found"' "$T/body"
# Lock contention: a POST /restart overlapping one in flight (stub restart sleeps 0.4s) gets 409.
: > "$T/ctl-calls"
curl -sS -X POST -o "$T/body1" -w '%{http_code}' "http://127.0.0.1:$CTL_PORT/restart" > "$T/code1" &
FIRST_PID=$!
for _ in $(seq 1 100); do grep -q '^systemctl restart' "$T/ctl-calls" && break; sleep 0.02; done
[[ "$(ctl_req POST /relay -d '{"proxy_id":1,"endpoint":"socks5://127.0.0.1:'"$UPSTREAM_PORT"'"}')" == 200 ]]
[[ "$(ctl_req POST /restart)" == 409 ]]
grep -Fq '"node action already in progress"' "$T/body"
wait "$FIRST_PID"
[[ "$(<"$T/code1")" == 200 ]]
[[ "$(ctl_req GET /status)" == 200 ]]
python3 - "$T/body" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert [e["proxy_id"] for e in d["proxy_traffic"]] == [1, 42, 43], d
PY
echo "FlareSolverr-Go installer and manager checks passed."
