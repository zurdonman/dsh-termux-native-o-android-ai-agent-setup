#!/usr/bin/env node
/**
 * termux-verify/fix-node-gyp.mjs
 *
 * Termux's Node.js reports process.config.variables.OS as "android", so the
 * config.gypi that node-gyp generates says OS: "android". gyp's "OS == android"
 * branches then reference the undefined android_ndk_path and native builds fail.
 *
 * The fix is one line: drop OS from the variables gyp copies, so gyp infers
 * "linux" from the host platform and uses the Termux sysroot.
 *
 * This is the same fix the upstream installer (lilyco-42/dsh-termux step 2)
 * applies, but it anchors on the exact text "const variables = config.variables\n"
 * and aborts the whole install when node-gyp's source drifts. This version
 * anchors on a regular expression, explains itself when it cannot patch, and is
 * idempotent — so install-termux.sh can run it BEFORE the upstream installer,
 * which then detects "delete variables.OS" and skips its own risky step.
 *
 * Usage:
 *   node termux-verify/fix-node-gyp.mjs            # patch node-gyp
 *   node termux-verify/fix-node-gyp.mjs --check    # verify only
 *
 * Exit codes: 0 patched/already patched, 1 not found or anchor missing.
 */

import fs from "node:fs";
import { execFileSync } from "node:child_process";

const MARK = "delete variables.OS";
const checkOnly = process.argv.includes("--check");

function fail(message) {
  console.error(`fix-node-gyp: ${message}`);
  process.exit(1);
}

let npmRoot;
try {
  npmRoot = execFileSync("npm", ["root", "-g"], { encoding: "utf8" }).trim();
} catch {
  fail("cannot run `npm root -g` (is npm installed?)");
}

const candidates = [
  process.env.NODE_GYP_CONFIG_GYPI,
  `${npmRoot}/npm/node_modules/node-gyp/lib/create-config-gypi.js`,
  `${npmRoot}/node-gyp/lib/create-config-gypi.js`,
].filter(Boolean);

const file = candidates.find((p) => fs.existsSync(p));
if (!file) {
  fail(
    `node-gyp's create-config-gypi.js was not found. Looked in:\n  ${candidates.join("\n  ")}\n` +
      "On Termux this normally means `pkg install -y nodejs` did not install npm.",
  );
}

const src = fs.readFileSync(file, "utf8");

if (src.includes(MARK)) {
  console.log(`fix-node-gyp: already patched ${file}`);
  process.exit(0);
}

// node-gyp 9/10/11 all keep this statement; only the semicolon varies.
const anchor = /^([ \t]*)const variables = config\.variables;?[ \t]*$/m;
const match = anchor.exec(src);
if (!match) {
  fail(
    `patch anchor "const variables = config.variables" not found in ${file}.\n` +
      "Check node-gyp's version, or install Termux's nodejs package again.",
  );
}
if (checkOnly) {
  fail(`node-gyp is not patched (${file})`);
}

const indent = match[1];
const replacement = [
  match[0],
  `${indent}// ${MARK}: Termux reports OS "android" but builds against its own`,
  `${indent}// linux-like sysroot, and gyp's android branches need android_ndk_path.`,
  `${indent}delete variables.OS;`,
].join("\n");

fs.copyFileSync(file, `${file}.orig`);
fs.writeFileSync(file, src.replace(anchor, replacement));
console.log(`fix-node-gyp: patched ${file}`);
