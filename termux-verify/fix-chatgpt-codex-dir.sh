#!/usr/bin/env bash
# Creates ~/.codex with mode 0700.
#
# Why it still matters on Termux:
#   * dsh-chatgpt-sub 0.11+ authenticates with the official "Sign in with ChatGPT"
#     flow and no longer writes ~/.codex/auth.json, so the login itself does not
#     need this directory.
#   * The 5-hour / weekly quota bar does: it reads the Codex CLI login at
#     ~/.codex/auth.json, which only exists after `codex login`. Creating the
#     directory up front keeps that read (and an old plugin) from failing.
#
# Historic bug, fixed upstream in dsh-chatgpt-sub 0.6.2 (issue #55): versions
# before 0.6.2 wrote ~/.codex/auth.json.tmp and renamed it to auth.json without
# creating the folder. On Termux ~/.codex does not exist, so the write failed
# with ENOENT after a successful browser login and the plugin reported
# "oauth.write-failed" ("Signed in, but it could not be saved locally").
#
# Idempotent: safe to run many times. Does not touch auth.json if it exists.
#
#   bash termux-verify/fix-chatgpt-codex-dir.sh

set -uo pipefail

CODEX_DIR="$HOME/.codex"

if [ -d "$CODEX_DIR" ]; then
  echo "already present: $CODEX_DIR"
else
  mkdir -p "$CODEX_DIR" || { echo "error: could not create $CODEX_DIR" >&2; exit 1; }
  echo "created: $CODEX_DIR"
fi
chmod 700 "$CODEX_DIR" || { echo "error: could not chmod $CODEX_DIR" >&2; exit 1; }
exit 0
