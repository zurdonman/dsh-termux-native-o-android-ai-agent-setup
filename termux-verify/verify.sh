#!/data/data/com.termux/files/usr/bin/bash
# Verifies the dsh installer on a REAL Android phone, running inside Termux.
#
# Usage (inside Termux, from the repo folder):
#   bash termux-verify/verify.sh
#
# Optional environment variables:
#   DSH_VERSION       @deepseek-ai/dsh version to install (default 0.2.2-rc.5)
#   DEEPSEEK_API_KEY  not required for install/boot checks; a dummy value is
#                     used if unset, so the installer does not prompt.
#
# It runs this repository's install-termux.sh (which now applies
# termux-verify/patch-dsh.mjs itself), then checks that dsh starts and `dsh web`
# answers, and finally runs termux-verify/checks.mjs.
#
# Output (send these back):
#   ~/dsh-verify/report.txt   one line per step: PASS / FAIL + short detail
#   ~/dsh-verify/full.log     full output of every step (secrets redacted)
set -u

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$HERE/.." && pwd)"
REPORT_DIR="$HOME/dsh-verify"
REPORT="$REPORT_DIR/report.txt"
LOG="$REPORT_DIR/full.log"
export DSH_VERSION="${DSH_VERSION:-0.2.2-rc.5}"

mkdir -p "$REPORT_DIR"
: > "$REPORT"
: > "$LOG"

say()   { echo "$*" | tee -a "$LOG"; }
record(){ echo "[$1] $2 $3" | tee -a "$REPORT" "$LOG"; }

# run <name> <command...> : output goes to the log only; result is PASS/FAIL
run() {
  local name="$1"; shift
  say "=== STEP: $name ($(date +%H:%M:%S)) ==="
  "$@" >> "$LOG" 2>&1
  local rc=$?
  if [ "$rc" -eq 0 ]; then
    record "$name" PASS "rc=0"
  else
    record "$name" FAIL "rc=$rc"
    { echo "--- last 25 lines of full.log for $name ---"; tail -n 25 "$LOG"; } >> "$REPORT"
  fi
  return "$rc"
}

say "dsh-termux verification started $(date)"
say "phone: $(/system/bin/getprop ro.product.manufacturer 2>/dev/null) $(/system/bin/getprop ro.product.model 2>/dev/null)"
say "android: $(/system/bin/getprop ro.build.version.release 2>/dev/null) (sdk $(/system/bin/getprop ro.build.version.sdk 2>/dev/null)) abi: $(/system/bin/getprop ro.product.cpu.abi 2>/dev/null)"
say "uname: $(uname -a)"
say "repo: $REPO_DIR (dsh $DSH_VERSION)"

run pkg-update pkg update -y
run pkg-base pkg install -y curl git tar

run installer bash "$REPO_DIR/install-termux.sh"
run dsh-version dsh --version

say "=== STEP: dsh-web ($(date +%H:%M:%S)) ==="
( cd "$HOME" && nohup dsh web --no-open > "$REPORT_DIR/web.log" 2>&1 & echo $! > "$REPORT_DIR/web.pid" )
code=000
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3080/ 2>/dev/null)
  [ -z "$code" ] && code=000
  [ "$code" != "000" ] && break
  sleep 5
done
cat "$REPORT_DIR/web.log" >> "$LOG" 2>/dev/null
if [ "$code" != "000" ]; then
  record dsh-web PASS "http=$code on 127.0.0.1:3080"
else
  record dsh-web FAIL "no HTTP response on 127.0.0.1:3080 after 300s (see full.log)"
fi
kill "$(cat "$REPORT_DIR/web.pid" 2>/dev/null)" 2>/dev/null
sleep 2

DSH_PKG="$(npm root -g)/@deepseek-ai/dsh/package.json"
say "=== STEP: native-checks ($(date +%H:%M:%S)) ==="
if [ -f "$DSH_PKG" ]; then
  node "$HERE/checks.mjs" "$DSH_PKG" 2>&1 | tee -a "$LOG" | grep '^CHECK ' | sed 's/^CHECK //' | tee -a "$REPORT"
else
  record native-checks FAIL "dsh package.json not found at $DSH_PKG"
fi

say "=== STEP: patched-files ==="
DSH_ROOT="$(npm root -g)/@deepseek-ai/dsh"
if node "$HERE/patch-dsh.mjs" --root "$DSH_ROOT" --check >> "$LOG" 2>&1; then
  record patched-files PASS "session, attachment, fs-local, shebang"
else
  record patched-files FAIL "run: node $HERE/patch-dsh.mjs"
fi

say "=== DONE $(date) ==="

# Redact secrets before the user shares the files.
for f in "$LOG" "$REPORT"; do
  sed -i -E 's/token=[A-Za-z0-9_-]+/token=REDACTED/g; s/sk-[A-Za-z0-9_-]{6,}/sk-REDACTED/g' "$f"
done

echo
echo "================ REPORT ================"
cat "$REPORT"
echo "========================================"
echo "Send back: $REPORT"
echo "If something failed also send: $LOG"
