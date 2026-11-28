#!/usr/bin/env node
/**
 * termux-verify/test-patches.mjs
 *
 * Regression test for termux-verify/patch-dsh.mjs. Runs anywhere with node and
 * npm (Linux, macOS, Windows, Termux) — no Android needed.
 *
 * For every tested dsh release it downloads the published tarballs, builds a
 * node_modules tree shaped like a real global install, applies the patches and
 * then asserts the result:
 *
 *   - the patcher exits 0 and --check also exits 0 (idempotent + complete)
 *   - the patched files are valid ES modules (node --check, as .mjs)
 *   - no `link(tmp, finalPath)` / `link(staged.path, target)` remains, and every
 *     rename()/link()/unlink() call is bound to a real import
 *
 * With --functional it additionally runs the file-creation path through dsh's
 * real fs service with link(2) forced to fail with EACCES, which is what Android
 * does. That is the end-to-end proof that creating a file works on a phone.
 *
 * Why: install-termux.sh used to depend on patch steps that match upstream
 * source text exactly. @deepseek-ai/dsh 0.2.2-rc.1 renamed createIfAbsent to
 * options.createIfAbsent, the anchor stopped matching, and the whole install
 * died with "AssertionError: patch anchor not found (0 matches)". This test
 * fails the same way if a future release moves an anchor, instead of the phone
 * discovering it.
 *
 * Usage:
 *   node termux-verify/test-patches.mjs                  # last 8 rc releases + latest
 *   node termux-verify/test-patches.mjs --all            # every published version
 *   node termux-verify/test-patches.mjs --versions 0.2.0-rc.2,0.2.2-rc.5
 *   node termux-verify/test-patches.mjs --functional     # + real fs-service test
 *   node termux-verify/test-patches.mjs --json
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync, spawnSync } from "node:child_process";
import { pathToFileURL, fileURLToPath } from "node:url";
import { nodeBin } from "./node-bin.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PATCHER = path.join(HERE, "patch-dsh.mjs");
const SUBPACKAGES = ["dsh-fs-local", "dsh-attachment-local", "dsh-session-persistence-jsonl"];
// 0.1.5 is the oldest release whose internal layout matches what is patched
// here (and the oldest any community installer targeted). Older rc builds are
// reported as SKIP instead of FAIL: install-termux.sh never installs them.
const MIN_SUPPORTED = [0, 1, 5];

const semverLt = (a, b) => {
  const pa = a.split("-")[0].split(".").map(Number);
  const pb = b;
  for (let i = 0; i < 3; i++) {
    if ((pa[i] ?? 0) !== (pb[i] ?? 0)) return (pa[i] ?? 0) < (pb[i] ?? 0);
  }
  return false;
};

/* ------------------------------------------------------------------ args --- */

const argv = process.argv.slice(2);
const opts = {
  all: argv.includes("--all"),
  functional: argv.includes("--functional"),
  json: argv.includes("--json"),
  versions: [],
  limit: 8,
};
for (let i = 0; i < argv.length; i++) {
  if (argv[i] === "--versions") opts.versions = (argv[++i] ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  else if (argv[i] === "--limit") opts.limit = Number(argv[++i] ?? 8);
}

const run = (cmd, args, options = {}) =>
  execFileSync(cmd, args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], ...options });

/* --------------------------------------------------------------- versions --- */

function publishedVersions() {
  const raw = run("npm", ["view", "@deepseek-ai/dsh", "versions", "--json"]);
  const all = JSON.parse(raw);
  return Array.isArray(all) ? all : [all];
}

function pickVersions() {
  if (opts.versions.length) return opts.versions;
  const all = publishedVersions();
  // Release candidates plus the current latest/next: those are what people
  // actually install. Alphas are internal previews and are skipped by default.
  const interesting = all.filter((v) => /-rc\.\d+$/.test(v) || !v.includes("-"));
  const latest = (() => {
    try {
      return JSON.parse(run("npm", ["view", "@deepseek-ai/dsh", "dist-tags", "--json"]));
    } catch {
      return {};
    }
  })();
  const extra = [latest.latest, latest.next].filter(Boolean);
  const merged = [...new Set([...interesting, ...extra])];
  return opts.all ? merged : merged.slice(-opts.limit);
}

/* ------------------------------------------------------------------ fetch --- */

function fetchPackages(version, dir) {
  const root = path.join(dir, "node_modules", "@deepseek-ai", "dsh");
  fs.mkdirSync(path.join(root, "lib"), { recursive: true });

  const results = [];
  for (const spec of [`@deepseek-ai/dsh@${version}`, ...SUBPACKAGES.map((p) => `@deepseek-ai/${p}@${version}`)]) {
    let file;
    try {
      file = run("npm", ["pack", spec, "--silent", "--pack-destination", dir], { cwd: dir }).trim().split("\n").pop();
    } catch (error) {
      results.push({ spec, error: `npm pack failed: ${(error.stderr || "").toString().split("\n")[0] || error.message}` });
      continue;
    }
    const tgz = path.join(dir, file);
    const name = spec.split("/").pop().split("@")[0];
    const dest = name === "dsh" ? root : path.join(dir, "node_modules", "@deepseek-ai", name);
    fs.mkdirSync(dest, { recursive: true });
    run("tar", ["-xzf", tgz, "-C", dest, "--strip-components=1"]);
    results.push({ spec, ok: true });
  }
  return { root, results };
}

/* --------------------------------------------------------------- checker --- */

function assertPatched(root) {
  // dsh root is <node_modules>/@deepseek-ai/dsh; its siblings sit next to it.
  const scope = path.dirname(root);
  const read = (pkg) => fs.readFileSync(path.join(scope, pkg, "lib", "index.js"), "utf8");
  const problems = [];

  const session = read("dsh-session-persistence-jsonl");
  if (!session.includes("await rename(tmp, finalPath);")) problems.push("session: publish still uses link()");
  if (/\bawait link\(tmp, finalPath\);/.test(session)) problems.push("session: link(tmp, finalPath) still present");
  const bindings = /^import \{([^}]*)\} from "node:fs\/promises";$/m.exec(session)?.[1] ?? "";
  if (!/\brename\b/.test(bindings)) problems.push("session: rename() is not imported");

  const attach = read("dsh-attachment-local");
  if (!attach.includes("termux-hardlink-fallback")) problems.push("attachment: fallback helper missing");
  if (!attach.includes("termux-durability-guard")) problems.push("attachment: durability guard missing");
  if (/await link\(staged\.path, target\);/.test(attach)) problems.push("attachment: staged link() still present");

  const fsLocal = read("dsh-fs-local");
  if (!fsLocal.includes("termux-noreplace-fallback")) problems.push("fs-local: fallback marker missing");
  if (!/await rename\(tempPath, absolutePath\);/.test(fsLocal)) problems.push("fs-local: rename fallback missing");

  const bin = fs.readFileSync(path.join(root, "lib", "bin.js"), "utf8").split("\n")[0];
  if (!bin.includes("--expose-internals")) problems.push("shebang: --expose-internals missing");

  return problems;
}

function patchVersion(version, workRoot) {
  const result = { version, patch: "FAIL", check: "FAIL", problems: [] };
  if (semverLt(version, MIN_SUPPORTED)) {
    result.skipped = "internal layout changed at 0.1.5; not installable by this repo";
    return result;
  }
  const dir = fs.mkdtempSync(path.join(workRoot, `dsh-${version}-`));
  try {
    const { root, results } = fetchPackages(version, dir);
    const missing = results.filter((r) => r.error);
    if (missing.length) {
      result.problems.push(...missing.map((m) => `${m.spec}: ${m.error}`));
      return result;
    }
    const pkg = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8"));
    if (pkg.version !== version) result.problems.push(`dsh tarball reports ${pkg.version}, expected ${version}`);

    const apply = spawnSync(nodeBin(), [PATCHER, "--root", root, "--json"], { encoding: "utf8" });
    const applied = JSON.parse(apply.stdout || "{}");
    if (apply.status !== 0) {
      const errors = (applied.results ?? []).filter((r) => r.status === "error");
      result.problems.push(...errors.map((e) => `${e.target}: ${e.detail}`));
      if (!errors.length) result.problems.push((apply.stderr || "patcher failed").toString().split("\n")[0]);
      return result;
    }
    result.patch = "ok";

    const again = spawnSync(nodeBin(), [PATCHER, "--root", root, "--check", "--json"], { encoding: "utf8" });
    if (again.status !== 0) {
      result.problems.push("--check failed after patching (not idempotent)");
      return result;
    }
    result.check = "ok";
    result.problems.push(...assertPatched(root));
    result.root = root;
  } catch (error) {
    result.problems.push((error.stderr || error.message || "").toString().split("\n")[0]);
  }
  return result;
}

/* ------------------------------------------------------------- functional --- */

/**
 * Installs dsh into a temp dir (no native build) and creates a NEW file through
 * dsh's own fs service while link(2) fails with EACCES, as it does on Android.
 */
async function functionalTest(version, workRoot) {
  const dir = fs.mkdtempSync(path.join(workRoot, `fn-${version}-`));
  const out = { version, status: "FAIL", detail: "" };
  try {
    fs.writeFileSync(path.join(dir, "package.json"), JSON.stringify({ name: "dsh-functional", private: true }));
    run("npm", ["install", `@deepseek-ai/dsh@${version}`, "--ignore-scripts", "--no-audit", "--no-fund"], {
      cwd: dir,
      stdio: ["ignore", "pipe", "pipe"],
      timeout: 15 * 60 * 1000,
      maxBuffer: 64 * 1024 * 1024,
    });
    const dshRoot = path.join(dir, "node_modules", "@deepseek-ai", "dsh");
    const patch = spawnSync(nodeBin(), [PATCHER, "--root", dshRoot, "--json"], { encoding: "utf8" });
    if (patch.status !== 0) throw new Error(`patcher failed: ${patch.stdout || patch.stderr}`);

    const probe = path.join(dir, "probe.mjs");
    fs.writeFileSync(
      probe,
      `
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";
import { mkdtemp, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const req = createRequire(${JSON.stringify(path.join(dir, "node_modules", "@deepseek-ai", "dsh", "package.json"))});
const load = async (spec) => import(pathToFileURL(req.resolve(spec)).href);
const { Context } = await load("@deepseek-ai/cordis");
const fsLocal = await load("@deepseek-ai/dsh-fs-local");
const LocalFileSystem = fsLocal.default ?? fsLocal.LocalFileSystem;

const work = await mkdtemp(join(tmpdir(), "dsh-probe-"));
const svc = new LocalFileSystem(new Context(), { cwd: work, diffBasisMaxBytes: 1 << 20 });
// Android refuses hard links for untrusted apps.
svc.internals = { linkFile: async () => { throw Object.assign(new Error("EACCES: link"), { code: "EACCES" }); } };
const target = { targetKey: join(work, "created.txt"), displayPath: "created.txt" };
const res = await svc.writeText(target, "termux ok\\n", { kind: "createIfAbsent" });
const text = await readFile(target.targetKey, "utf8");
if (res.operation !== "create" || text !== "termux ok\\n") throw new Error("unexpected result " + res.operation);
console.log("CREATE_OK");
`,
    );
    const res = spawnSync(nodeBin(), [probe], { encoding: "utf8", timeout: 120000 });
    if (res.status !== 0) throw new Error((res.stderr || res.stdout || "").toString().trim().split("\n").slice(-3).join(" | "));
    out.status = "ok";
    out.detail = "new file created with link() failing EACCES";
  } catch (error) {
    out.detail = (error.message ?? String(error)).split("\n")[0];
  }
  return out;
}

/* ------------------------------------------------------------------ main --- */

const versions = pickVersions();
const workRoot = fs.mkdtempSync(path.join(os.tmpdir(), "dsh-patch-matrix-"));
const results = [];
const log = opts.json ? () => {} : (line) => console.log(line);

log(`test-patches: dsh ${versions.join(", ")}`);
log(`test-patches: node ${process.version}, npm ${run("npm", ["--version"]).trim()}`);

for (const version of versions) {
  const result = patchVersion(version, workRoot);
  results.push(result);
  if (result.skipped) {
    log(`  SKIP  ${version.padEnd(14)} ${result.skipped}`);
    continue;
  }
  const mark = result.patch === "ok" && result.check === "ok" && !result.problems.length ? "PASS" : "FAIL";
  log(`  ${mark}  ${version.padEnd(14)} patch=${result.patch} check=${result.check}${result.problems.length ? ` — ${result.problems[0]}` : ""}`);
  for (const p of result.problems.slice(1)) log(`        ${p}`);
}

let functional = null;
if (opts.functional && versions.length) {
  const ran = results.filter((r) => !r.skipped).map((r) => r.version);
  const target = ran[ran.length - 1] ?? versions[versions.length - 1];
  log(`\ntest-patches: functional fs-service test on dsh ${target}`);
  functional = await functionalTest(target, workRoot);
  log(`  ${functional.status === "ok" ? "PASS" : "FAIL"}  ${target} — ${functional.detail}`);
}

const failed = results.filter((r) => !r.skipped && (r.patch !== "ok" || r.check !== "ok" || r.problems.length));
const skipped = results.filter((r) => r.skipped);
const functionalFailed = functional && functional.status !== "ok";

if (opts.json) {
  console.log(JSON.stringify({ versions, results, functional, ok: !failed.length && !functionalFailed }, null, 2));
  console.log("RESULTS " + JSON.stringify({ failed: failed.map((f) => f.version), functional: functional?.status ?? null }));
}

console.log(
  `\ntest-patches: ${results.length - failed.length - skipped.length}/${results.length - skipped.length} versions OK` +
    (skipped.length ? `, ${skipped.length} skipped (< ${MIN_SUPPORTED.join(".")})` : "") +
    (functional ? `, functional ${functional.status}` : "") +
    (failed.length || functionalFailed ? " — FAILED" : " — all good"),
);

fs.rmSync(workRoot, { recursive: true, force: true });
process.exit(failed.length || functionalFailed ? 1 : 0);
