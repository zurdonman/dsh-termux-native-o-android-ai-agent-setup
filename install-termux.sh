#!/data/data/com.termux/files/usr/bin/bash
# One-command installer for DeepSeek Harness (dsh) on Termux (Android, arm64).
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/zurdonman/dsh-termux-native-o-android-ai-agent-setup/main/bootstrap-termux.sh)
#
# That one command clones or updates the repo and runs this script. Or, by hand:
#   git clone https://github.com/zurdonman/dsh-termux-native-o-android-ai-agent-setup.git
#   cd dsh-termux-native-o-android-ai-agent-setup
#   bash install-termux.sh
#
# Steps:
#   1. Base packages (git, curl, tar, nodejs, python) and pkg upgrade.
#   2. node-gyp fix. Done BEFORE the upstream installer so its own anchor-based
#      step is skipped (see termux-verify/fix-node-gyp.mjs).
#   3. The lilyco-42/dsh-termux installer, pinned to a commit and to a dsh
#      version. It builds node-pty, koffi and sharp natively. It asks for your
#      DeepSeek API key, so run this from a terminal, not a pipe.
#      Its own patch steps (5-8) are best effort: they match upstream source
#      text exactly and break whenever dsh changes a line. When they do, this
#      script continues and applies this repository's patches instead.
#   4. pnpm, which dsh uses to install plugins.
#   5. Android fixes:
#        - termux-verify/patch-dsh.mjs           (file publication: writes,
#          attachments, session saves, --expose-internals shebang)
#        - termux-verify/fix-require-builtin.sh  (dsh web does not start otherwise)
#        - termux-verify/fix-ripgrep.sh          (glob/grep tools)
#        - termux-verify/fix-flock.sh            (session locks)
#        - termux-verify/fix-rename-import.sh    (belt and braces for rename())
#        - termux-verify/fix-chatgpt-codex-dir.sh (ChatGPT plugin sign-in save)
#   6. DeepSeek API key (only if the upstream installer did not ask for it) and
#      the self-check in termux-verify/checks.mjs.
#
# Re-running is safe: every step skips work that is already done.
#
# Environment:
#   DSH_VERSION     npm version of @deepseek-ai/dsh to install
#                   (default: 0.2.2-rc.5 — the release this repo is tested against)
#   DSH_NDK_TARGET  clang target for the native modules. Defaults to the
#                   upstream aarch64-unknown-linux-android30 (real phones).
#                   The Android/x86_64 emulator test sets it to x86_64.

set -uo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
# Pinned lilyco-42/dsh-termux commit (main as of 2026-10-11). Change it to update.
LILYCO_SHA="36b7cc87a03e3a45dabcdede70404370f14aa688"
LILYCO_URL="https://codeload.github.com/lilyco-42/dsh-termux/tar.gz/${LILYCO_SHA}"
# Pinned dsh release: upstream changes its internals between rc builds and every
# release so far has moved a line that the patches anchor on. Override with
# DSH_VERSION=... to try a newer one (then run the self-check).
DSH_VERSION="${DSH_VERSION:-0.2.2-rc.5}"
WORK_DIR="$HOME/dsh-install"

step() { printf '\n\033[1;36m==> %s\033[0m\n' "$1"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$1"; }
die() { printf '\n\033[1;31merror:\033[0m %s\n' "$1" >&2; exit 1; }
has_dsh() { [ -f "$(npm root -g 2>/dev/null)/@deepseek-ai/dsh/package.json" ]; }

if [ ! -d /data/data/com.termux ]; then
  die "this script must run inside Termux (install it from F-Droid)."
fi

step "1/6 Base packages"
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

# Order matters on a fresh Termux: upgrading after installing leaves binaries
# linked against the old libc++/openssl ("CANNOT LINK EXECUTABLE ... cannot
# locate symbol"), which breaks curl and node. Upgrade first, then install.
pkg update -y || warn "pkg update failed; continuing with the current package lists."
pkg upgrade -y || die "pkg upgrade failed (see messages above)."
# nodejs: dsh 0.2.2 requires Node >= 24.9.0 and Termux ships 24/26. python is
# needed by node-gyp for the native modules.
pkg install -y git curl tar nodejs python || die "pkg install failed (see messages above)."
for dep in curl node; do
  if command -v "$dep" >/dev/null 2>&1 && ! "$dep" --version >/dev/null 2>&1; then
    warn "$dep cannot run (stale libc++/openssl); reinstalling the runtime libraries..."
    pkg install -y --reinstall libc++ openssl libcurl curl nodejs || true
    break
  fi
done
for dep in curl node; do
  command -v "$dep" >/dev/null 2>&1 || die "$dep is not installed."
  "$dep" --version >/dev/null 2>&1 \
    || die "$dep cannot run. Repair with: pkg upgrade -y && pkg install -y --reinstall libc++ openssl libcurl curl nodejs"
done
echo "    node $(node -v 2>/dev/null) npm $(npm -v 2>/dev/null)"

step "2/6 node-gyp fix"
node "$REPO_DIR/termux-verify/fix-node-gyp.mjs" \
  || warn "could not patch node-gyp; the upstream installer will try its own way."

# npm 12 (shipped with Termux's Node 26) refuses to run dependency install
# scripts unless they are allow-listed, and prints:
#   npm warn install-scripts   node-pty@... (install: node-gyp rebuild)
#   npm warn install-scripts   koffi@... (install: node ./cnoke.cjs ...)
# Without those scripts node-pty and koffi have no binary and the agent's
# terminal tool fails on the phone. Allow them for this user (idempotent).
# node-pty is the one that matters (the agent's terminal). koffi is left out on
# purpose: koffi 3.x builds through cnoke, which spawns `process.execPath` to run
# a .cjs script, and on Android process.execPath is the dynamic linker, so the
# build dies with `linker: error: ".../trampolines.cjs" has bad ELF magic` and
# takes the whole npm install down with it. termux-verify/fix-flock.sh covers the
# locking feature koffi would provide.
NATIVE_SCRIPTS="node-pty,@deepseek-ai/dsh-subprocess-local,protobufjs"
# One compile job at a time: clang with the default -j$(nproc) peaks high enough
# to get the process killed on a 4 GB phone/emulator while koffi and sharp build.
export MAKEFLAGS="-j${DSH_JOBS:-1}"
export npm_config_jobs=1
npm config set allow-scripts "$NATIVE_SCRIPTS" --location=user >/dev/null 2>&1 || true

step "3/6 dsh ${DSH_VERSION} (lilyco-42/dsh-termux installer, commit ${LILYCO_SHA:0:7})"
rm -rf "$WORK_DIR" && mkdir -p "$WORK_DIR"
curl -fsSL "$LILYCO_URL" | tar -xz -C "$WORK_DIR" || die "could not download the installer from $LILYCO_URL"
INSTALLER_DIR="$(ls -d "$WORK_DIR"/dsh-termux-* 2>/dev/null | head -1)"
[ -f "$INSTALLER_DIR/install.sh" ] || die "install.sh not found in the downloaded archive."
# Pin the dsh version: the upstream script installs whatever `latest` is, which
# is how the patches below drifted in the first place.
sed -i.bak "s|^npm install -g @deepseek-ai/dsh$|npm install -g @deepseek-ai/dsh@${DSH_VERSION}|" \
  "$INSTALLER_DIR/install.sh"
grep -q "@deepseek-ai/dsh@${DSH_VERSION}" "$INSTALLER_DIR/install.sh" \
  || warn "could not pin the dsh version in the upstream installer; it will install latest."
# Phones are arm64; the CI emulator is x86_64 and must build for its own arch.
if [ -n "${DSH_NDK_TARGET:-}" ]; then
  sed -i "s|^NDK_TARGET=.*|NDK_TARGET=\"${DSH_NDK_TARGET}\"|" "$INSTALLER_DIR/install.sh"
  if grep -q "NDK_TARGET=\"${DSH_NDK_TARGET}\"" "$INSTALLER_DIR/install.sh"; then
    echo "    native target: ${DSH_NDK_TARGET}"
  else
    warn "could not set NDK_TARGET=${DSH_NDK_TARGET} in the upstream installer."
  fi
fi
if (cd "$INSTALLER_DIR" && bash install.sh); then
  :
elif has_dsh; then
  # The upstream script runs with `set -e`: one drifted anchor in its patch
  # steps aborts everything that comes after, including its API-key step.
  warn "the upstream installer stopped at its own patch steps (it matches dsh"
  warn "source text exactly and dsh changed). dsh itself is installed; this"
  warn "repository's patches are applied below instead."
elif ! has_dsh; then
  warn "the upstream installer failed before installing dsh."
  warn "installing @deepseek-ai/dsh@${DSH_VERSION} directly instead..."
  export CFLAGS="--target=${DSH_NDK_TARGET:-aarch64-unknown-linux-android30}"
  export CXXFLAGS="$CFLAGS"
  npm install -g --allow-scripts="$NATIVE_SCRIPTS" "@deepseek-ai/dsh@${DSH_VERSION}" \
    || die "npm install -g @deepseek-ai/dsh@${DSH_VERSION} failed (see messages above)."
  has_dsh || die "dsh still not installed after npm install (see messages above)."
  # sharp has no android-arm64 prebuilt: build it against Termux's libvips, as
  # the upstream installer's step 4 does.
  SHARP_DIR="$(npm root -g)/@deepseek-ai/dsh/node_modules/sharp"
  NODE_GYP_BIN="$(npm root -g)/npm/node_modules/node-gyp/bin/node-gyp.js"
  if [ -d "$SHARP_DIR" ] && [ -f "$NODE_GYP_BIN" ] \
     && ! compgen -G "$SHARP_DIR/src/build/Release/sharp-android-*.node" >/dev/null; then
    echo "    building sharp against system libvips..."
    ( cd "$SHARP_DIR" && SHARP_FORCE_GLOBAL_LIBVIPS=1 CFLAGS="$CFLAGS" CXXFLAGS="$CXXFLAGS" \
        node "$NODE_GYP_BIN" rebuild --directory=src ) >/dev/null 2>&1 \
      || warn "building sharp failed; image tools may not work."
  fi
fi

# Native modules: verify they load, and rebuild them with the scripts allowed if
# the install skipped them. This runs BEFORE the patches because reinstalling dsh
# would overwrite patched files.
DSH_PKG="$(npm root -g)/@deepseek-ai/dsh/package.json"
native_ok() {
  node -e '
    const { createRequire } = require("node:module");
    const req = createRequire(process.argv[1]);
    try { req("node-pty"); } catch (error) { console.log("node-pty: " + String(error.message).split("\n")[0]); process.exit(1); }
    try { req("koffi"); } catch { console.log("koffi: not available on Android (optional)"); }
  ' "$DSH_PKG" 2>&1
}
if [ -f "$DSH_PKG" ]; then
  if native_ok; then
    echo "    node-pty and koffi load correctly."
  else
    warn "node-pty/koffi are missing or broken; rebuilding them with install scripts allowed..."
    export CFLAGS="--target=${DSH_NDK_TARGET:-aarch64-unknown-linux-android30}"
    export CXXFLAGS="$CFLAGS"
    npm install -g --allow-scripts="$NATIVE_SCRIPTS" "@deepseek-ai/dsh@${DSH_VERSION}" \
      || warn "rebuilding node-pty/koffi failed; the terminal tool may not work."
  fi
fi

step "4/6 pnpm (used by dsh to install plugins)"
if command -v pnpm >/dev/null 2>&1; then
  echo "    pnpm $(pnpm --version) already installed."
else
  npm install -g pnpm || die "npm install -g pnpm failed."
fi

step "5/6 Android fixes"
node "$REPO_DIR/termux-verify/patch-dsh.mjs" || die "patch-dsh.mjs failed (see messages above)."
bash "$REPO_DIR/termux-verify/fix-require-builtin.sh" || die "fix-require-builtin.sh failed."
bash "$REPO_DIR/termux-verify/fix-ripgrep.sh" || die "fix-ripgrep.sh failed."
bash "$REPO_DIR/termux-verify/fix-flock.sh" || die "fix-flock.sh failed."
bash "$REPO_DIR/termux-verify/fix-rename-import.sh" || die "fix-rename-import.sh failed."
bash "$REPO_DIR/termux-verify/fix-chatgpt-codex-dir.sh" || die "fix-chatgpt-codex-dir.sh failed."

step "6/6 API key and self-check"
RC_FILE="$HOME/.bashrc"
if [ -z "${DEEPSEEK_API_KEY:-}" ] && ! grep -q '^export DEEPSEEK_API_KEY=' "$RC_FILE" 2>/dev/null; then
  if [ -r /dev/tty ]; then
    printf '    Paste your DeepSeek API key (hidden; press Enter to skip): ' > /dev/tty
    PERSIST_KEY=""
    IFS= read -r -s PERSIST_KEY < /dev/tty || true
    printf '\n' > /dev/tty
    if [ -n "$PERSIST_KEY" ]; then
      touch "$RC_FILE"
      grep -v '^export DEEPSEEK_API_KEY=' "$RC_FILE" > "$RC_FILE.tmp" 2>/dev/null || true
      printf "export DEEPSEEK_API_KEY='%s'\n" "$PERSIST_KEY" >> "$RC_FILE.tmp"
      mv "$RC_FILE.tmp" "$RC_FILE"
      echo "    saved to $RC_FILE (restart Termux or run: source ~/.bashrc)"
    else
      echo "    no key given: set it later from the dsh web UI, or export DEEPSEEK_API_KEY=..."
    fi
  else
    echo "    no terminal to ask for a key; set it later from the dsh web UI."
  fi
fi

DSH_PKG="$(npm root -g)/@deepseek-ai/dsh/package.json"
FAILS=0
if [ -f "$DSH_PKG" ]; then
  node "$REPO_DIR/termux-verify/checks.mjs" "$DSH_PKG" | tee "$WORK_DIR/checks.txt" | sed 's/^CHECK //'
  FAILS=$(grep -c ' FAIL' "$WORK_DIR/checks.txt" || true)
else
  echo "    dsh package.json not found at $DSH_PKG"
  FAILS=1
fi

echo
if [ "$FAILS" -eq 0 ] && command -v dsh >/dev/null 2>&1; then
  printf '\033[1;32mInstallation finished.\033[0m dsh version: %s\n' "$(dsh --version 2>/dev/null | head -1)"
  echo "Start the web UI with:  dsh web"
  echo "(Stop it with Ctrl+C. Open the URL it prints in the Android browser.)"
  exit 0
fi
printf '\033[1;33mFinished with %s failing check(s).\033[0m\n' "$FAILS"
echo "Send back: $WORK_DIR/checks.txt (and the messages above)."
exit 1
