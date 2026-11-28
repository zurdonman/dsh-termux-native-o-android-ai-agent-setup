#!/usr/bin/env bash
# Host side (GitHub runner; the emulator is already booted by
# reactivecircus/android-emulator-runner, which owns AVD creation and KVM).
#
#   run-on-emulator.sh <patch|full>
#
# 1. installs the Termux APK (github-debug build, which allows `run-as`)
# 2. waits for Termux to extract its bootstrap
# 3. copies .github/termux-ci/termux-ci.sh and termux-verify/ into Termux
# 4. runs termux-ci.sh there as com.termux
# 5. copies the logs back to ci-logs/ and writes ci-logs/summary.txt
set -uo pipefail

MODE="${1:?usage: run-on-emulator.sh <patch|full>}"
PKG=com.termux
PREFIX_T=/data/data/com.termux/files/usr
HOME_T=/data/data/com.termux/files/home
OUT="${GITHUB_WORKSPACE:-$PWD}/ci-logs"
ABI="${EMULATOR_ABI:-x86_64}"
REPO_SLUG="${GITHUB_REPOSITORY:-zurdonman/dsh-termux-native-o-android-ai-agent-setup}"
BRANCH="${GITHUB_REF_NAME:-main}"
REPO_URL="https://codeload.github.com/${REPO_SLUG}/tar.gz/refs/heads/${BRANCH}"

mkdir -p "$OUT"
: > "$OUT/summary.txt"
exec > >(tee -a "$OUT/host.log") 2>&1

note() { echo "[host $(date -u +%H:%M:%S)] $*"; }
record() { echo "[host] $1 $2" >> "$OUT/summary.txt"; }

collect_logs() {
  adb logcat -d -t 3000 > "$OUT/logcat.txt" 2>/dev/null || true
  adb shell "run-as $PKG cat $HOME_T/ci/ci.log" > "$OUT/ci.log" 2>/dev/null || true
  adb shell "run-as $PKG cat $HOME_T/ci/summary.txt" > "$OUT/termux-summary.txt" 2>/dev/null || true
  adb shell "run-as $PKG cat $HOME_T/ci/web.log" > "$OUT/web.log" 2>/dev/null || true
  adb shell "run-as $PKG cat $HOME_T/ci/npm.log" > "$OUT/npm.log" 2>/dev/null || true
  adb shell "run-as $PKG cat $HOME_T/ci/installer.log" > "$OUT/installer.log" 2>/dev/null || true
  [ -s "$OUT/termux-summary.txt" ] && cat "$OUT/termux-summary.txt" >> "$OUT/summary.txt"
}

fail() {
  note "FAIL: $*"
  record host-FAIL "$*"
  collect_logs
  exit 1
}

note "mode=$MODE abi=$ABI repo=$REPO_SLUG@$BRANCH"
note "device: $(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r') (sdk $(adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r')), abi $(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')"

# ---------- Termux ----------
APK="${GITHUB_WORKSPACE:-$PWD}/ci-apk/termux.apk"
[ -f "$APK" ] || fail "Termux APK not found at $APK"
note "installing Termux"
adb install -r -g "$APK" > "$OUT/adb-install.txt" 2>&1 || fail "Termux APK install (see adb-install.txt)"
record termux-install PASS "github-debug $ABI"

adb shell am start -n "$PKG/com.termux.app.TermuxActivity" > /dev/null 2>&1 || true

note "waiting for the Termux bootstrap (first launch extracts it)"
ready=0
for i in $(seq 1 90); do
  if adb shell "run-as $PKG sh -c 'test -x $PREFIX_T/bin/bash && echo READY'" 2>/dev/null | tr -d '\r' | grep -q READY; then
    ready=1
    note "bootstrap ready after $((i * 10))s"
    break
  fi
  sleep 10
done
[ "$ready" -eq 1 ] || fail "Termux bootstrap never appeared (run-as or bootstrap problem)"
record termux-bootstrap PASS "run-as works"

# ---------- copy scripts in ----------
adb shell "run-as $PKG sh -c 'mkdir -p $HOME_T/ci $HOME_T/repo-scripts'" || fail "could not create ~/ci"
adb shell "run-as $PKG sh -c 'cat > $HOME_T/ci/termux-ci.sh'" < .github/termux-ci/termux-ci.sh || fail "push termux-ci.sh"
note "running termux-ci.sh $MODE inside Termux"

# ---------- run ----------
# stdin from /dev/null: adb shell leaves it half-open and anything that reads it
# (dpkg asking about a config file) blocks the job until the timeout.
adb shell "run-as $PKG $PREFIX_T/bin/bash $HOME_T/ci/termux-ci.sh '$MODE' '$REPO_URL' '$ABI' '$BRANCH'" < /dev/null
rc=$?
note "termux-ci.sh exit code: $rc"

# ---------- collect ----------
collect_logs
if grep -q FAIL "$OUT/summary.txt" 2>/dev/null; then
  note "there are failing steps (see summary.txt / ci.log)"
  exit 1
fi
[ "$rc" -eq 0 ] || note "warning: termux-ci.sh exited $rc (non-fatal steps only)"
exit 0
