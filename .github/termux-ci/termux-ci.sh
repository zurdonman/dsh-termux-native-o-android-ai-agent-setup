#!/data/data/com.termux/files/usr/bin/bash
# Runs INSIDE the Termux app on an Android emulator, as the com.termux uid.
#
#   termux-ci.sh <mode> <repo-tarball-url> <abi> [branch]
#     mode = patch   installs only the packages the publication patches touch
#                    (dsh-fs-local and friends, no native builds), applies
#                    termux-verify/patch-dsh.mjs and creates a file through dsh's
#                    fs service on a real Android kernel, where link(2) is
#                    genuinely refused with EACCES. ~10 min. This is the check
#                    that catches installer drift.
#     mode = full    runs install-termux.sh end to end (native builds included),
#                    then `dsh --version`, boot `dsh web` and checks.mjs.
#                    Slow on an emulated CPU (30-90+ min).
#
# Writes ~/ci/summary.txt (one PASS/FAIL line per step) and ~/ci/ci.log (all
# output), which the host copies out with `adb shell run-as`.
#
# Notes on robustness:
#   - `adb shell` gives the script no usable stdin, so every package manager
#     call runs with stdin from /dev/null. Without that, a dpkg conffile
#     question blocks the job forever (seen in CI: 40+ min on `pkg upgrade`).
#   - Every long step has a timeout, so a hang becomes a FAIL line instead of an
#     expired job.
#   - Packages are upgraded BEFORE anything is installed: on a fresh Termux,
#     installing first leaves binaries linked against the old libc++/openssl
#     ("CANNOT LINK EXECUTABLE curl: cannot locate symbol SSL_set_quic_...").

export PREFIX=/data/data/com.termux/files/usr
export HOME=/data/data/com.termux/files/home
export TMPDIR=$PREFIX/tmp
export PATH=$PREFIX/bin
export LANG=en_US.UTF-8
export TERM=xterm-256color
export SHELL=$PREFIX/bin/bash
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
export CI=true
if [ -f "$PREFIX/lib/libtermux-exec.so" ]; then
  export LD_PRELOAD="$PREFIX/lib/libtermux-exec.so"
fi

MODE="${1:?usage: termux-ci.sh <patch|full> <repo-tarball-url> [abi] [branch]}"
REPO_URL="${2:?usage: termux-ci.sh <patch|full> <repo-tarball-url> [abi] [branch]}"
ABI="${3:-aarch64}"
BRANCH="${4:-main}"
DSH_VERSION="${DSH_VERSION:-0.2.2-rc.5}"

CI_DIR=$HOME/ci
LOG=$CI_DIR/ci.log
SUMMARY=$CI_DIR/summary.txt
REPO=$HOME/repo
mkdir -p "$CI_DIR"
: > "$LOG"
: > "$SUMMARY"

say() { echo "$*" | tee -a "$LOG"; }
record() { echo "[$1] $2 $3" | tee -a "$LOG" >> "$SUMMARY"; }
# run_step <name> <timeout-seconds> <command...>
run_step() {
  local name="$1" limit="$2"; shift 2
  say "=== STEP: $name (timeout ${limit}s, $(date -u +%H:%M:%S) UTC) ==="
  timeout "$limit" "$@" < /dev/null >> "$LOG" 2>&1
  local rc=$?
  if [ "$rc" -eq 0 ]; then record "$name" PASS "rc=0"; else record "$name" FAIL "rc=$rc"; fi
  return "$rc"
}

say "termux-ci mode=$MODE $(date -u)"
say "uname: $(uname -a)"
say "android: $(/system/bin/getprop ro.build.version.release 2>/dev/null) sdk=$(/system/bin/getprop ro.build.version.sdk 2>/dev/null) abi=$(/system/bin/getprop ro.product.cpu.abi 2>/dev/null) (emulator abi=$ABI)"
say "termux prefix: $PREFIX"

# Keep the installed configuration when a package ships a new conffile, and
# never stop to ask. On a fresh Termux, `pkg upgrade` stops at openssl.cnf
# ("end of file on stdin at conffile prompt") in any non-interactive run, which
# leaves openssl half-configured and breaks apt for everything after it.
APT_CONF="${PREFIX:-/data/data/com.termux/files/usr}/etc/apt/apt.conf.d/99-termux-noninteractive"
mkdir -p "$(dirname "$APT_CONF")" 2>/dev/null || true
cat > "$APT_CONF" <<'APTCONF' 2>/dev/null || true
// Written by dsh-termux-native-o-android-ai-agent-setup (install-termux.sh).
// Do not ask about conffiles: keep what is installed.
Dpkg::Options {
  "--force-confdef";
  "--force-confold";
};
APTCONF

run_step pkg-update 600 pkg update -y
# Upgrade before installing anything (see the note at the top).
run_step pkg-upgrade 1800 pkg upgrade -y
run_step pkg-base 900 pkg install -y curl git tar
run_step pkg-node 900 pkg install -y nodejs
if ! node -v >/dev/null 2>&1; then
  say "node is installed but cannot run; reinstalling libc++ and nodejs"
  run_step pkg-node-repair 900 pkg install -y --reinstall libc++ openssl libcurl curl nodejs
fi
if ! node -v >/dev/null 2>&1; then
  say "node still broken:"
  node -v 2>&1 | tee -a "$LOG"
  record node-broken FAIL "node cannot run (libc++/openssl mismatch)"
  exit 1
fi
if ! curl --version >/dev/null 2>&1; then
  say "curl is installed but cannot run; reinstalling openssl and libcurl"
  run_step curl-repair 900 pkg install -y --reinstall openssl libcurl curl
fi
say "node: $(node -v) npm: $(npm -v)"
record node-ok PASS "$(node -v)"

say "=== STEP: fetch repo ($REPO_URL) ==="
rm -rf "$REPO"; mkdir -p "$REPO"
fetched=0
for attempt in 1 2 3; do
  say "curl attempt $attempt"
  if curl -fsSL --retry 2 --max-time 180 "$REPO_URL" -o "$CI_DIR/repo.tgz" >> "$LOG" 2>&1 \
     && tar -xzf "$CI_DIR/repo.tgz" -C "$REPO" --strip-components=1 >> "$LOG" 2>&1; then
    fetched=1; break
  fi
  say "curl attempt $attempt failed: $(tail -n 2 "$LOG" | tr '\n' ' ')"
  sleep 5
done
if [ "$fetched" -ne 1 ]; then
  say "tarball download failed, trying git clone (uses github.com)"
  SLUG="${REPO_URL#https://codeload.github.com/}"; SLUG="${SLUG%/tar.gz*}"
  rm -rf "$REPO"; mkdir -p "$REPO"
  if timeout 300 git clone --depth 1 --branch "$BRANCH" "https://github.com/${SLUG}.git" "$REPO" >> "$LOG" 2>&1; then
    fetched=1
  fi
fi
if [ "$fetched" -eq 1 ]; then
  record repo-fetch PASS "branch tarball"
else
  record repo-fetch FAIL "could not download $REPO_URL (see ci.log)"
  exit 1
fi

# The upstream installer compiles native modules for aarch64; on an x86_64
# emulator the same target must be x86_64 or clang builds the wrong architecture.
if [ "$ABI" = "x86_64" ]; then
  export DSH_NDK_TARGET="x86_64-unknown-linux-android30"
  record install-adaptation INFO "NDK target aarch64 -> x86_64 (emulator only, not a phone test)"
fi

if [ "$MODE" = "patch" ]; then
  # Only the packages the publication patches touch (plus their small dependency
  # closure). No dsh dependency tree and no native builds: fast on an emulator.
  WORK=$HOME/patchtest
  rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK" || exit 1
  export npm_config_loglevel=error
  export npm_config_fund=false

  say "=== STEP: install patched packages (no native builds) ==="
  if timeout 1800 npm install --ignore-scripts --no-audit --no-fund --omit=optional \
      "@deepseek-ai/dsh-fs-local@$DSH_VERSION" \
      "@deepseek-ai/dsh-attachment-local@$DSH_VERSION" \
      "@deepseek-ai/dsh-session-persistence-jsonl@$DSH_VERSION" \
      > "$CI_DIR/npm.log" 2>&1; then
    record npm-install PASS "fs-local, attachment-local, session-persistence-jsonl"
  else
    record npm-install FAIL "npm install failed (see npm.log)"; tail -n 20 "$CI_DIR/npm.log" >> "$LOG"
  fi
  # The dsh launcher itself, unpacked without its dependency tree: patch-dsh.mjs
  # only reads its package.json and lib/bin.js (for the shebang).
  mkdir -p "$WORK/tgz"
  if timeout 600 npm pack "@deepseek-ai/dsh@$DSH_VERSION" --silent --pack-destination "$WORK/tgz" >> "$LOG" 2>&1; then
    mkdir -p "$WORK/node_modules/@deepseek-ai/dsh"
    tar -xzf "$WORK"/tgz/*.tgz -C "$WORK/node_modules/@deepseek-ai/dsh" --strip-components=1 >> "$LOG" 2>&1
    record dsh-tarball PASS "$DSH_VERSION"
  else
    record dsh-tarball FAIL "npm pack @deepseek-ai/dsh@$DSH_VERSION"
  fi

  DSH_ROOT="$WORK/node_modules/@deepseek-ai/dsh"
  say "=== STEP: patch-dsh ==="
  node "$REPO/termux-verify/patch-dsh.mjs" --root "$DSH_ROOT" --node "$(command -v node)" 2>&1 | tee -a "$LOG"
  if [ "${PIPESTATUS[0]}" -eq 0 ]; then record patch-dsh PASS "dsh $DSH_VERSION"; else record patch-dsh FAIL "see ci.log"; fi

  say "=== STEP: patch-dsh --check ==="
  if node "$REPO/termux-verify/patch-dsh.mjs" --root "$DSH_ROOT" --check 2>&1 | tee -a "$LOG"; then
    record patch-check PASS "all markers present"
  else
    record patch-check FAIL "marker missing"
  fi

  say "=== STEP: android hard-link behaviour ==="
  cat > "$WORK/link.mjs" <<'LINK'
import { link, writeFile, mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
const d = await mkdtemp(join(tmpdir(), "hl-"));
await writeFile(join(d, "a"), "x");
try { await link(join(d, "a"), join(d, "b")); console.log("LINK_OK"); }
catch (e) { console.log("LINK_" + e.code); }
LINK
  node "$WORK/link.mjs" 2>&1 | tee -a "$LOG" | grep -q "LINK_EACCES" \
    && record hardlink-blocked PASS "Android refuses link(2) with EACCES" \
    || record hardlink-blocked INFO "link(2) not refused on this image; fallback not exercised"

  # The real end-to-end check: create a new file through dsh's fs service with
  # NO injection. On Android the kernel refuses link(), so this only passes when
  # the rename fallback is in place.
  say "=== STEP: fs-service create file (real Android EACCES) ==="
  cat > "$WORK/probe.mjs" <<'PROBE'
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";
import { mkdtemp, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const req = createRequire(join(process.cwd(), "node_modules", "@deepseek-ai", "dsh", "package.json"));
const load = async (spec) => import(pathToFileURL(req.resolve(spec)).href);
const { Context } = await load("@deepseek-ai/cordis");
const fsLocal = await load("@deepseek-ai/dsh-fs-local");
const LocalFileSystem = fsLocal.default ?? fsLocal.LocalFileSystem;

const work = await mkdtemp(join(tmpdir(), "dsh-probe-"));
const svc = new LocalFileSystem(new Context(), { cwd: work, diffBasisMaxBytes: 1 << 20 });
const target = { targetKey: join(work, "created.txt"), displayPath: "created.txt" };
const res = await svc.writeText(target, "termux ok\n", { kind: "createIfAbsent" });
const text = await readFile(target.targetKey, "utf8");
if (res.operation !== "create") throw new Error("operation=" + res.operation);
if (text !== "termux ok\n") throw new Error("content=" + JSON.stringify(text));
console.log("CREATE_OK");
PROBE
  if (cd "$WORK" && node probe.mjs 2>&1 | tee -a "$LOG" | grep -q CREATE_OK); then
    record fs-create-file PASS "new file created through dsh-fs-local on Android"
  else
    record fs-create-file FAIL "creating a new file failed (see ci.log)"
  fi

  # Control: the same test on an unpatched copy must fail. This proves the PASS
  # above comes from the patch and not from a lax image.
  say "=== STEP: control (unpatched copy must fail) ==="
  rm -rf "$WORK/control" && mkdir -p "$WORK/control"
  cp -r "$WORK/node_modules" "$WORK/control/node_modules"
  for f in dsh-fs-local dsh-attachment-local dsh-session-persistence-jsonl; do
    if [ -f "$WORK/control/node_modules/@deepseek-ai/$f/lib/index.js.orig" ]; then
      cp "$WORK/control/node_modules/@deepseek-ai/$f/lib/index.js.orig" "$WORK/control/node_modules/@deepseek-ai/$f/lib/index.js"
    fi
  done
  if [ -f "$WORK/control/node_modules/@deepseek-ai/dsh/lib/bin.js.orig" ]; then
    cp "$WORK/control/node_modules/@deepseek-ai/dsh/lib/bin.js.orig" "$WORK/control/node_modules/@deepseek-ai/dsh/lib/bin.js"
  fi
  if (cd "$WORK/control" && node ../probe.mjs 2>&1 | tee -a "$LOG" | grep -q "FS_IO_ERROR"); then
    record control-unpatched PASS "unpatched dsh fails with FS_IO_ERROR (as reported on the phone)"
  else
    record control-unpatched INFO "unpatched dsh did not fail; check the control copy"
  fi
else
  # Full install: the real thing, native modules included.
  export DEEPSEEK_API_KEY=sk-ci-dummy
  export DSH_VERSION
  say "=== STEP: install-termux.sh (this is the long one) ==="
  # No subshell around the pipe: PIPESTATUS is what tells us the installer's own
  # exit code (tee always returns 0, which hid a failed install in an earlier run).
  ( cd "$REPO" || exit 1
    timeout 9000 bash install-termux.sh < /dev/null 2>&1 > "$CI_DIR/installer.log"
    echo "installer rc=$?" > "$CI_DIR/installer.rc" )
  cat "$CI_DIR/installer.log" >> "$LOG"
  installer_rc=$(sed -n 's/^installer rc=//p' "$CI_DIR/installer.rc" 2>/dev/null)
  if [ "${installer_rc:-1}" = "0" ]; then
    record installer PASS "install-termux.sh rc=0"
  else
    record installer FAIL "install-termux.sh rc=${installer_rc:-unknown} (see installer.log)"
    # Record why, so the next run does not need a live log: disk, memory and the
    # tail of the installer output.
    { df -h "$PREFIX" 2>&1; echo; head -3 /proc/meminfo; echo; free -m 2>&1 | head -3; } >> "$LOG"
  fi

  run_step dsh-version 120 dsh --version

  say "=== STEP: dsh web ==="
  ( cd "$HOME" && nohup dsh web --no-open > "$CI_DIR/web.log" 2>&1 & echo $! > "$CI_DIR/web.pid" )
  code=000
  for _ in $(seq 1 90); do
    code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3080/ 2>/dev/null)
    [ -z "$code" ] && code=000
    [ "$code" != "000" ] && break
    sleep 5
  done
  tail -n 30 "$CI_DIR/web.log" 2>/dev/null | tee -a "$LOG"
  if [ "$code" != "000" ]; then record dsh-web PASS "http=$code on 127.0.0.1:3080"; else record dsh-web FAIL "no HTTP after 450s"; fi
  kill "$(cat "$CI_DIR/web.pid" 2>/dev/null)" 2>/dev/null

  DSH_PKG="$(npm root -g)/@deepseek-ai/dsh/package.json"
  say "=== STEP: checks.mjs ==="
  if [ -f "$DSH_PKG" ]; then
    node "$REPO/termux-verify/checks.mjs" "$DSH_PKG" 2>&1 | tee -a "$LOG" | grep '^CHECK ' | sed 's/^CHECK //' | tee -a "$SUMMARY"
  else
    record checks FAIL "dsh package.json not found"
  fi
fi

say "=== DONE $(date -u) ==="
echo "--- summary ---" | tee -a "$LOG"
cat "$SUMMARY"
