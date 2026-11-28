#!/data/data/com.termux/files/usr/bin/bash
# Runs INSIDE the Termux app on an Android emulator, as the com.termux uid.
#
#   termux-ci.sh <mode> <repo-tarball-url> <abi> [branch]
#     mode = patch   download dsh without compiling native modules, apply
#                    termux-verify/patch-dsh.mjs inside Android, then create a
#                    file through dsh's fs service (real EACCES on link(2)).
#                    ~10-20 min. This is the check that catches installer drift.
#     mode = full    run install-termux.sh end to end (native builds included),
#                    then `dsh --version`, boot `dsh web` and run checks.mjs.
#                    Slow on an emulated CPU (30-90+ min).
#
# Writes ~/ci/summary.txt (one PASS/FAIL line per step) and ~/ci/ci.log (all
# output), which the host copies out with `adb shell run-as`.

export PREFIX=/data/data/com.termux/files/usr
export HOME=/data/data/com.termux/files/home
export TMPDIR=$PREFIX/tmp
export PATH=$PREFIX/bin
export LANG=en_US.UTF-8
export TERM=xterm-256color
export SHELL=$PREFIX/bin/bash
if [ -f "$PREFIX/lib/libtermux-exec.so" ]; then
  export LD_PRELOAD="$PREFIX/lib/libtermux-exec.so"
fi

MODE="${1:?usage: termux-ci.sh <patch|full> <repo-tarball-url> [abi]}"
REPO_URL="${2:?usage: termux-ci.sh <patch|full> <repo-tarball-url> [abi]}"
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
run_step() {
  local name="$1"; shift
  say "=== STEP: $name ($(date -u +%H:%M:%S) UTC) ==="
  "$@" >> "$LOG" 2>&1
  local rc=$?
  if [ "$rc" -eq 0 ]; then record "$name" PASS "rc=0"; else record "$name" FAIL "rc=$rc"; fi
  return "$rc"
}

say "termux-ci mode=$MODE $(date -u)"
say "uname: $(uname -a)"
say "android: $(/system/bin/getprop ro.build.version.release 2>/dev/null) sdk=$(/system/bin/getprop ro.build.version.sdk 2>/dev/null) abi=$(/system/bin/getprop ro.product.cpu.abi 2>/dev/null) (emulator abi=$ABI)"
say "termux prefix: $PREFIX"

run_step pkg-update pkg update -y
# Upgrade BEFORE installing anything: on a fresh Termux, installing first leaves
# binaries linked against the old libc++/openssl and they cannot start
# ("CANNOT LINK EXECUTABLE curl: cannot locate symbol SSL_set_quic_...").
run_step pkg-upgrade pkg upgrade -y
run_step pkg-base pkg install -y curl git tar
run_step pkg-node pkg install -y nodejs
if ! node -v >/dev/null 2>&1; then
  say "node is installed but broken; reinstalling libc++ and nodejs"
  run_step pkg-node-repair bash -c "pkg install -y --reinstall libc++ nodejs"
fi
node -v >> "$LOG" 2>&1 || { say "node still broken:"; node -v 2>&1 | tee -a "$LOG"; record node-broken FAIL "node cannot run (libc++ mismatch)"; exit 1; }
say "node: $(node -v) npm: $(npm -v)"

say "=== STEP: fetch repo ($REPO_URL) ==="
rm -rf "$REPO"; mkdir -p "$REPO"
fetched=0
for attempt in 1 2 3; do
  say "curl attempt $attempt"
  if curl -fsSL --retry 2 --max-time 120 "$REPO_URL" -o "$CI_DIR/repo.tgz" >> "$LOG" 2>&1 \
     && tar -xzf "$CI_DIR/repo.tgz" -C "$REPO" --strip-components=1 >> "$LOG" 2>&1; then
    fetched=1; break
  fi
  say "curl attempt $attempt failed: $(tail -n 2 "$LOG" | tr '\n' ' ')"
  sleep 5
done
if [ "$fetched" -ne 1 ]; then
  say "tarball download failed, trying git clone (needs git, uses github.com)"
  SLUG="${REPO_URL#https://codeload.github.com/}"; SLUG="${SLUG%/tar.gz*}"
  rm -rf "$REPO"; mkdir -p "$REPO"
  if git clone --depth 1 --branch "$BRANCH" "https://github.com/${SLUG}.git" "$REPO" >> "$LOG" 2>&1; then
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
  sed -i 's/aarch64-unknown-linux-android30/x86_64-unknown-linux-android30/g; s/^NDK_TARGET="aarch64/NDK_TARGET="x86_64/' \
    "$REPO/install-termux.sh" 2>/dev/null
  record install-adaptation INFO "NDK target aarch64 -> x86_64 (emulator only, not a phone test)"
fi

if [ "$MODE" = "patch" ]; then
  # No native builds: enough to exercise the publication patches on a real
  # Android kernel, where link(2) is genuinely refused with EACCES.
  WORK=$HOME/patchtest
  rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK" || exit 1
  export npm_config_loglevel=error
  run_step npm-install-dsh bash -c "cd '$WORK' && npm init -y >/dev/null && npm install @deepseek-ai/dsh@'$DSH_VERSION' --ignore-scripts --no-audit --no-fund"

  DSH_ROOT="$WORK/node_modules/@deepseek-ai/dsh"
  say "=== STEP: patch-dsh ==="
  node "$REPO/termux-verify/patch-dsh.mjs" --root "$DSH_ROOT" --node "$(command -v node)" 2>&1 | tee -a "$LOG"
  patched_rc=${PIPESTATUS[0]}
  if [ "$patched_rc" -eq 0 ]; then record patch-dsh PASS "dsh $DSH_VERSION"; else record patch-dsh FAIL "rc=$patched_rc"; fi

  say "=== STEP: patch-dsh --check ==="
  if node "$REPO/termux-verify/patch-dsh.mjs" --root "$DSH_ROOT" --check 2>&1 | tee -a "$LOG"; then
    record patch-check PASS "all markers present"
  else
    record patch-check FAIL "marker missing"
  fi

  say "=== STEP: android hard-link behaviour ==="
  node -e '
    const { link, writeFile, mkdtemp } = require("node:fs/promises");
    const { tmpdir } = require("node:os");
    const { join } = require("node:path");
    (async () => {
      const d = await mkdtemp(join(tmpdir(), "hl-"));
      await writeFile(join(d, "a"), "x");
      try { await link(join(d, "a"), join(d, "b")); console.log("LINK_OK"); }
      catch (e) { console.log("LINK_" + e.code); }
    })();
  ' 2>&1 | tee -a "$LOG" | grep -q "LINK_EACCES" \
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

  # Same script without the patch, as a control: it must fail. This proves the
  # PASS above comes from the patch and not from a lax image.
  say "=== STEP: control (unpatched copy must fail) ==="
  rm -rf "$WORK/control" && mkdir -p "$WORK/control"
  cp -r "$WORK/node_modules" "$WORK/control/node_modules"
  for f in dsh-fs-local/lib/index.js dsh-attachment-local/lib/index.js dsh-session-persistence-jsonl/lib/index.js; do
    [ -f "$WORK/control/node_modules/@deepseek-ai/$f.orig" ] && cp "$WORK/control/node_modules/@deepseek-ai/$f.orig" "$WORK/control/node_modules/@deepseek-ai/$f"
  done
  [ -f "$WORK/control/node_modules/@deepseek-ai/dsh/lib/bin.js.orig" ] && cp "$WORK/control/node_modules/@deepseek-ai/dsh/lib/bin.js.orig" "$WORK/control/node_modules/@deepseek-ai/dsh/lib/bin.js"
  if (cd "$WORK/control" && node ../probe.mjs 2>&1 | tee -a "$LOG" | grep -q "FS_IO_ERROR"); then
    record control-unpatched PASS "unpatched dsh fails with FS_IO_ERROR (as reported)"
  else
    record control-unpatched INFO "unpatched dsh did not fail; check the control copy"
  fi
else
  # Full install: the real thing, native modules included.
  export DEEPSEEK_API_KEY=sk-ci-dummy
  export DSH_VERSION
  say "=== STEP: install-termux.sh (this is the long one) ==="
  if (cd "$REPO" && bash install-termux.sh 2>&1 | tee -a "$LOG"); then
    record installer PASS "install-termux.sh rc=0"
  else
    record installer FAIL "install-termux.sh non-zero (see ci.log)"
  fi

  run_step dsh-version dsh --version

  say "=== STEP: dsh web ==="
  ( cd "$HOME" && nohup dsh web --no-open > "$CI_DIR/web.log" 2>&1 & echo $! > "$CI_DIR/web.pid" )
  code=000
  for _ in $(seq 1 90); do
    code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3080/ 2>/dev/null || echo 000)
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
