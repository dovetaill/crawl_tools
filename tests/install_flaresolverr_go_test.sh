#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bash -n "$ROOT/install_flaresolverr_go.sh"
bash -n "$ROOT/manage_flaresolverr_go.sh"
INSTALL_HELP="$(bash "$ROOT/install_flaresolverr_go.sh" --help)"
MANAGE_HELP="$(bash "$ROOT/manage_flaresolverr_go.sh" help)"
grep -q '52783' <<<"$INSTALL_HELP"
grep -q '49152-65535' <<<"$INSTALL_HELP"
grep -q 'BROWSER_POOL_SIZE=1' "$ROOT/install_flaresolverr_go.sh"
grep -q 'MAX_MEMORY_MB=1200' "$ROOT/install_flaresolverr_go.sh"
grep -q 'MAX_TIMEOUT=90s' "$ROOT/install_flaresolverr_go.sh"
grep -q 'MAX_SESSIONS=1' "$ROOT/install_flaresolverr_go.sh"
grep -q 'CLEARANCE_CACHE_ENABLED=true' "$ROOT/install_flaresolverr_go.sh"
grep -q 'CLEARANCE_TTL=25m' "$ROOT/install_flaresolverr_go.sh"
grep -q 'PROXY_STRATEGY=sticky-domain' "$ROOT/install_flaresolverr_go.sh"
grep -q 'TRUSTED_PROXIES=127.0.0.1/32' "$ROOT/install_flaresolverr_go.sh"
grep -q 'MemoryMax=850M' "$ROOT/install_flaresolverr_go.sh"
grep -q 'TasksMax=1024' "$ROOT/install_flaresolverr_go.sh"
! grep -q 'MemoryHigh=' "$ROOT/install_flaresolverr_go.sh" || exit 1
grep -q 'flaresolverr-go-watchdog.timer' "$ROOT/install_flaresolverr_go.sh"
grep -q 'flaresolverr-go-watchdog.timer' "$ROOT/manage_flaresolverr_go.sh"
grep -q 'CPUQuota=100%' "$ROOT/install_flaresolverr_go.sh"
grep -q 'listen 0.0.0.0:' "$ROOT/install_flaresolverr_go.sh"
grep -q 'auth_basic_user_file' "$ROOT/install_flaresolverr_go.sh"
grep -q 'sha256sum -c' "$ROOT/install_flaresolverr_go.sh"
grep -q 'Xvfb' "$ROOT/install_flaresolverr_go.sh"
grep -q 'install -d -m 0755 /usr/local/libexec' "$ROOT/install_flaresolverr_go.sh"
grep -q 'test-target' <<<"$MANAGE_HELP"
grep -q 'set-port' <<<"$MANAGE_HELP"
grep -q 'set-credentials' <<<"$MANAGE_HELP"
grep -q 'refresh-scripts' <<<"$MANAGE_HELP"
grep -q 'apply-tuning' <<<"$MANAGE_HELP"
! grep -qi 'obscura' "$ROOT/install_flaresolverr_go.sh"
! grep -qi 'obscura' "$ROOT/manage_flaresolverr_go.sh"
# Regression: the distribution VERSION must not overwrite the upstream release.
grep -q '^FS_RELEASE="v0.11.1"$' "$ROOT/install_flaresolverr_go.sh"
grep -Fq '/releases/download/$FS_RELEASE/$ASSET' "$ROOT/install_flaresolverr_go.sh"
grep -Fxq 'FS_VERSION=$FS_RELEASE' "$ROOT/install_flaresolverr_go.sh"
(
  eval "$(grep '^FS_RELEASE=' "$ROOT/install_flaresolverr_go.sh")"
  VERSION="13 (trixie)"
  [[ "$FS_RELEASE" == "v0.11.1" ]]
)

# Watchdog: installer and manager must write identical files; exercise the script with PATH stubs.
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
heredoc(){
  awk -v start="cat > \"\$$2\" <<'EOF'" '{l=$0; sub(/^[ \t]+/, "", l)} l==start{f=1; next} f&&$0=="EOF"{exit} f' "$1"
}
for var in WATCHDOG WATCHDOG_SERVICE WATCHDOG_TIMER; do
  body="$(heredoc "$ROOT/install_flaresolverr_go.sh" "$var")"
  [[ -n "$body" && "$body" == "$(heredoc "$ROOT/manage_flaresolverr_go.sh" "$var")" ]]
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
echo "FlareSolverr-Go installer and manager checks passed."
