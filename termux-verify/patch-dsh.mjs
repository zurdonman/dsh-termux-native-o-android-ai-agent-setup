#!/usr/bin/env node
/**
 * termux-verify/patch-dsh.mjs
 *
 * Makes @deepseek-ai/dsh usable on Android/Termux by fixing the three places
 * where dsh publishes files with hard links. Android refuses link(2) for
 * untrusted apps (EACCES), so without these patches:
 *
 *   dsh-fs-local                      create-file writes fail with FS_IO_ERROR
 *                                     ("cannot write ...: EACCES: link")
 *   dsh-attachment-local              read_image cannot store an image, and
 *                                     the durability walk cannot open /data/data
 *   dsh-session-persistence-jsonl     saving/creating a session fails
 *                                     ("rename is not defined" when link() was
 *                                     swapped for rename() without importing it)
 *
 * It also makes sure the dsh launcher shebang carries --expose-internals, which
 * dsh's HMR service needs (there is no android binding for
 * node-addon-require-builtin).
 *
 * Why this file exists: install-termux.sh used to rely only on the patch steps
 * of lilyco-42/dsh-termux. Those steps match upstream source text exactly, and
 * dsh changed the text in 0.2.2-rc.1 (createIfAbsent -> options.createIfAbsent),
 * so step 8 aborted the whole installer with
 * "AssertionError: patch anchor not found (0 matches): dsh may have changed"
 * while step 5 silently left rename() unimported. This patcher does not depend
 * on whole-block text: it anchors on the smallest stable line, tolerates the
 * known upstream variants, verifies its own result, and is idempotent.
 *
 * Usage (inside Termux, after dsh is installed):
 *
 *   node termux-verify/patch-dsh.mjs             # patch, and verify what it did
 *   node termux-verify/patch-dsh.mjs --check     # verify only, change nothing
 *   node termux-verify/patch-dsh.mjs --json      # machine-readable result
 *
 * Options:
 *   --root <dir>   dsh package directory         (default: $(npm root -g)/@deepseek-ai/dsh)
 *   --node <path>  node binary for the shebang   (default: the running node)
 *   --check        do not write; exit 1 if any patch is missing
 *   --json         print one JSON object instead of the report
 *   --quiet        only errors
 *
 * Exit codes: 0 ok, 1 patch missing (--check) or anchor not found, 2 setup error.
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";
import { nodeBin } from "./node-bin.mjs";

const MARK = {
  session: "termux-session-publish",
  durability: "termux-durability-guard",
  attachment: "termux-hardlink-fallback",
  fsLocal: "termux-noreplace-fallback",
};

class PatchError extends Error {}

/* ------------------------------------------------------------------ args --- */

function parseArgs(argv) {
  const opts = { check: false, json: false, quiet: false, root: "", node: "" };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--check") opts.check = true;
    else if (a === "--json") opts.json = true;
    else if (a === "--quiet") opts.quiet = true;
    else if (a === "--root") opts.root = argv[++i] ?? "";
    else if (a === "--node") opts.node = argv[++i] ?? "";
    else if (a === "-h" || a === "--help") {
      console.log(fs.readFileSync(new URL(import.meta.url), "utf8").split("*/")[0].replace(/^[#!\/\*\s]+/gm, ""));
      process.exit(0);
    } else {
      console.error(`patch-dsh: unknown argument "${a}" (try --help)`);
      process.exit(2);
    }
  }
  return opts;
}

/* --------------------------------------------------------------- helpers --- */

const count = (src, needle) => src.split(needle).length - 1;

function globalNodeModules() {
  // npm root -g is the only reliable way to find the real global prefix in
  // Termux (npm may live under $PREFIX/lib/node_modules).
  return execFileSync("npm", ["root", "-g"], { encoding: "utf8" }).trim();
}

function resolveDshRoot(opts) {
  const candidates = [];
  if (opts.root) candidates.push(opts.root);
  if (process.env.DSH_ROOT) candidates.push(process.env.DSH_ROOT);
  try {
    candidates.push(path.join(globalNodeModules(), "@deepseek-ai", "dsh"));
  } catch {
    /* npm missing: fall through to the explicit --root path */
  }
  for (const c of candidates) {
    if (c && fs.existsSync(path.join(c, "package.json"))) return path.resolve(c);
  }
  throw new PatchError(
    `dsh not found (looked in: ${candidates.filter(Boolean).join(", ") || "nowhere"}).\n` +
      "  Install it first, or pass --root /path/to/@deepseek-ai/dsh",
  );
}

/**
 * Find one of dsh's internal packages. npm may place it inside dsh's own
 * node_modules or hoist it next to dsh, and plugins create further copies
 * under ~/.dsh, so every candidate is searched in order.
 */
function resolveModuleFile(dshRoot, pkg) {
  const names = [`@deepseek-ai/${pkg}/lib/index.js`];
  const bases = [
    path.join(dshRoot, "node_modules"),
    path.dirname(path.dirname(dshRoot)), // <node_modules>/@deepseek-ai/dsh -> <node_modules>
    path.join(os.homedir(), ".dsh", "profiles", "node_modules"),
  ];
  for (const base of bases) {
    for (const name of names) {
      const p = path.join(base, name);
      if (fs.existsSync(p)) return p;
    }
  }
  return null;
}

function readText(file) {
  return fs.readFileSync(file, "utf8");
}

function assertOnce(src, needle, what) {
  const n = count(src, needle);
  if (n !== 1) throw new PatchError(`${what}: expected exactly 1 occurrence, found ${n}`);
}

function fsPromiseBindings(src) {
  const m = /^import \{([^}]*)\} from "node:fs\/promises";$/m.exec(src);
  if (!m) return null;
  return m[1]
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean)
    .map((s) => s.split(/\s+as\s+/).pop().trim());
}

function ensureFsPromiseBinding(src, name) {
  const m = /^import \{([^}]*)\} from "node:fs\/promises";$/m.exec(src);
  if (!m) throw new PatchError('no `import { ... } from "node:fs/promises";` line found');
  const names = m[1]
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  if (names.some((n) => n.split(/\s+as\s+/).pop().trim() === name)) return { src, changed: false };
  const next = src.replace(
    m[0],
    `import { ${[...names, name].sort((a, b) => a.localeCompare(b)).join(", ")} } from "node:fs/promises";`,
  );
  return { src: next, changed: true };
}

/* ---------------------------------------------------------------- patches --- */

/**
 * dsh-session-persistence-jsonl: publish a session log with rename() instead of
 * link(), and make sure rename is actually imported (this is the half the old
 * installer forgot: it rewrote the call site but left the import alone, so every
 * session save died with "rename is not defined").
 */
function patchSession(src) {
  let out = src;
  let changed = false;

  const hasRenameCall = /\bawait rename\(tmp, finalPath\);/.test(out);
  if (!hasRenameCall && !out.includes(MARK.session)) {
    const callRe = /^([ \t]*)await link\(tmp, finalPath\);[ \t]*$/m;
    const matches = out.match(new RegExp(callRe.source, "gm")) ?? [];
    if (matches.length !== 1) {
      throw new PatchError(
        `session publish anchor not found (${matches.length} matches for \`await link(tmp, finalPath);\`)`,
      );
    }
    out = out.replace(
      callRe,
      `$1await rename(tmp, finalPath); // ${MARK.session}: Android refuses link(2) for untrusted apps`,
    );
    changed = true;
  }

  if (/\brename\(/.test(out)) {
    const bound = ensureFsPromiseBinding(out, "rename");
    if (bound.changed) {
      out = bound.src;
      changed = true;
    }
  }
  return { src: out, changed };
}

/**
 * dsh-attachment-local: (a) let the durability walk skip ancestors an untrusted
 * app cannot open (/ , /data, /data/data) instead of failing the whole write;
 * (b) publish staged objects with rename() when link() is refused.
 */
function patchAttachment(src) {
  let out = src;
  let changed = false;

  if (!out.includes(MARK.durability)) {
    const openRe = /^([ \t]*)const handle = await open\(path, constants\.O_RDONLY\);$/m;
    if (!openRe.test(out)) {
      throw new PatchError("attachment durability anchor not found (`const handle = await open(path, constants.O_RDONLY);`)");
    }
    out = out.replace(openRe, (_m, ind) =>
      [
        `${ind}let handle;`,
        `${ind}try {`,
        `${ind}\thandle = await open(path, constants.O_RDONLY);`,
        `${ind}} catch (error) {`,
        `${ind}\t/* ${MARK.durability}: an untrusted Android app cannot open "/", "/data" or "/data/data" */`,
        `${ind}\tif (error.code === "EACCES" || error.code === "EPERM" || error.code === "ENOENT") return;`,
        `${ind}\tthrow error;`,
        `${ind}}`,
      ].join("\n"),
    );
    changed = true;
  }

  // Rewrite the call sites before inserting the helpers: the helpers contain a
  // link(source, target) call themselves, and it must not be rewritten.
  const swaps = [
    ["await link(staged.path, target);", "await publishStagedName(staged.path, target);"],
    ["await link(source, target);", "await publishStagedName(source, target);"],
  ];
  for (const [from, to] of swaps) {
    if (out.includes(to)) continue;
    assertOnce(out, from, `attachment publish call \`${from}\``);
    out = out.replace(from, to);
    changed = true;
  }
  if (!out.includes("await removeStagedName(staged.path);")) {
    assertOnce(out, "await unlink(staged.path);", "attachment staging cleanup");
    out = out.replace("await unlink(staged.path);", "await removeStagedName(staged.path);");
    changed = true;
  }

  if (!out.includes(MARK.attachment)) {
    const fnRe = /^async function publishStagedObject\(root, target, staged\) \{$/m;
    if (!fnRe.test(out)) {
      throw new PatchError("attachment publish anchor not found (`async function publishStagedObject(root, target, staged) {`)");
    }
    const helpers = [
      "/**",
      " * Publish one staged object into place.",
      " * POSIX links are the cheapest atomic publish, but Android refuses link()",
      " * for untrusted apps (EACCES: no hard links). rename() inside the same",
      " * private root is equally atomic, so fall back to it. rename() replaces an",
      " * existing target instead of raising EEXIST, which is safe here because",
      " * targets are content-addressed: an object already at `target` holds the",
      " * same digest as the bytes being published.",
      " */",
      `/* ${MARK.attachment} */`,
      "async function publishStagedName(source, target) {",
      "\ttry {",
      "\t\tawait link(source, target);",
      "\t} catch (error) {",
      "\t\tif (!(error instanceof Error && \"code\" in error && error.code === \"EACCES\")) throw error;",
      "\t\tawait rename(source, target);",
      "\t}",
      "}",
      "/** Remove a staging name, tolerating one already consumed by the rename fallback. */",
      "async function removeStagedName(path) {",
      "\ttry {",
      "\t\tawait unlink(path);",
      "\t} catch (error) {",
      "\t\tif (!(error instanceof Error && \"code\" in error && error.code === \"ENOENT\")) throw error;",
      "\t}",
      "}",
      "async function publishStagedObject(root, target, staged) {",
    ].join("\n");
    out = out.replace(fnRe, helpers);
    changed = true;
  }

  const bound = ensureFsPromiseBinding(out, "rename");
  if (bound.changed) {
    out = bound.src;
    changed = true;
  }
  return { src: out, changed };
}

/**
 * dsh-fs-local: create-file writes publish with link() for no-replace semantics.
 * Android refuses it, so fall back to rename() and keep the surrounding guard
 * (which still refuses to clobber a file the caller has not read).
 *
 * Anchors on the `if (...) try {` line plus the link call, so both upstream
 * spellings work: `createIfAbsent !== void 0` (<= 0.2.1) and
 * `options.createIfAbsent` (>= 0.2.2-rc.1).
 */
function patchFsLocal(src) {
  if (src.includes(MARK.fsLocal)) return { src, changed: false };

  const re = /^([ \t]*)(if \((?:[^()\n]|\([^()\n]*\))*\) try \{)\n([ \t]*)await linkFile\(tempPath, absolutePath\);[ \t]*$/m;
  const m = re.exec(src);
  if (!m) {
    throw new PatchError(
      "fs-local publish anchor not found (no `if (...) try {` + `await linkFile(tempPath, absolutePath);` pair)",
    );
  }
  assertOnce(src, "await linkFile(tempPath, absolutePath);", "fs-local publication call");
  const ind = m[1];
  const replacement = [
    `${m[2]}`,
    `${ind}\ttry {`,
    `${ind}\t\tawait linkFile(tempPath, absolutePath);`,
    `${ind}\t} catch (error) {`,
    `${ind}\t\t/* ${MARK.fsLocal}: Android refuses link(2) for untrusted apps; rename() is equally atomic in the same root */`,
    `${ind}\t\tif (!(error instanceof Error && "code" in error && error.code === "EACCES")) throw error;`,
    `${ind}\t\tawait rename(tempPath, absolutePath);`,
    `${ind}\t}`,
  ].join("\n");

  let out = src.replace(re, replacement);
  const bound = ensureFsPromiseBinding(out, "rename");
  out = bound.src;
  return { src: out, changed: true };
}

/** dsh launcher: HMR needs --expose-internals and there is no Android binding. */
function patchShebang(src, nodeBin) {
  if (!src.startsWith("#!")) return { src, changed: false, note: "no shebang" };
  const nl = src.indexOf("\n");
  const first = src.slice(0, nl);
  if (first.includes("--expose-internals")) return { src, changed: false };
  return {
    src: `#!${nodeBin} --expose-internals${src.slice(nl)}`,
    changed: true,
  };
}

/* ------------------------------------------------------------ verification --- */

let checkFlagSupported;

/**
 * Parse `src` as an ES module without executing it.
 *
 * `node --check <file>` is the fast path, but it is not always available:
 * on Android process.execPath is the linker (see node-bin.mjs), and some Node
 * builds reject the flag. The fallback parses with vm.SourceTextModule under
 * --experimental-vm-modules, which only compiles and never runs the module.
 */
function syntaxCheck(src, label) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dsh-patch-"));
  const file = path.join(dir, "check.mjs");
  const node = nodeBin();
  try {
    fs.writeFileSync(file, src);

    if (checkFlagSupported === undefined) {
      try {
        execFileSync(node, ["--check", "--input-type=module"], { input: "export const ok = 1;\n", stdio: "pipe" });
        checkFlagSupported = true;
      } catch {
        checkFlagSupported = false;
      }
    }

    if (checkFlagSupported) {
      execFileSync(node, ["--check", file], { stdio: "pipe" });
      return;
    }

    const parser = path.join(dir, "parse.mjs");
    fs.writeFileSync(
      parser,
      `import { SourceTextModule } from "node:vm";\n` +
        `import { readFileSync } from "node:fs";\n` +
        `new SourceTextModule(readFileSync(process.argv[2], "utf8"));\n`,
    );
    execFileSync(node, ["--experimental-vm-modules", "--no-warnings", parser, file], { stdio: "pipe" });
  } catch (error) {
    const detail = (error.stderr?.toString() || error.message || "").trim().split("\n")[0];
    throw new PatchError(`${label}: patched file is not valid JavaScript (${detail})`);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

/** Static sanity: every rename()/link()/unlink() call must be bound. */
function checkBindings(src, label) {
  const bindings = fsPromiseBindings(src);
  if (!bindings) return;
  for (const name of ["rename", "link", "unlink"]) {
    if (!new RegExp(`(^|[^.\\w$])${name}\\(`, "m").test(src)) continue;
    const declared =
      bindings.includes(name) ||
      new RegExp(`^(export )?(async )?(function|const|let|var|class) +${name}\\b`, "m").test(src);
    if (!declared) throw new PatchError(`${label}: ${name}() is called but not imported (would throw at runtime)`);
  }
}

const EXPECTATIONS = {
  session: (src) => src.includes("await rename(tmp, finalPath);"),
  attachment: (src) => src.includes(MARK.attachment) && src.includes(MARK.durability),
  fsLocal: (src) => src.includes(MARK.fsLocal),
};

/* ------------------------------------------------------------------ main --- */

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const dshRoot = resolveDshRoot(opts);
  if (!opts.node) opts.node = nodeBin();
  const dshPkg = JSON.parse(readText(path.join(dshRoot, "package.json")));
  const targets = [
    { name: "session", pkg: "dsh-session-persistence-jsonl", file: resolveModuleFile(dshRoot, "dsh-session-persistence-jsonl"), patch: patchSession, expect: EXPECTATIONS.session, optional: false },
    { name: "attachment", pkg: "dsh-attachment-local", file: resolveModuleFile(dshRoot, "dsh-attachment-local"), patch: patchAttachment, expect: EXPECTATIONS.attachment, optional: false },
    { name: "fsLocal", pkg: "dsh-fs-local", file: resolveModuleFile(dshRoot, "dsh-fs-local"), patch: patchFsLocal, expect: EXPECTATIONS.fsLocal, optional: false },
    { name: "shebang", pkg: "@deepseek-ai/dsh", file: path.join(dshRoot, "lib", "bin.js"), patch: (src) => patchShebang(src, opts.node), expect: (src) => src.startsWith("#!") && src.slice(0, src.indexOf("\n")).includes("--expose-internals"), optional: false },
  ];

  const results = [];
  for (const t of targets) {
    const result = { target: t.name, package: t.pkg, file: t.file ?? null, status: "skip", changed: false, detail: "" };
    try {
      if (!t.file || !fs.existsSync(t.file)) {
        if (t.optional) {
          result.status = "skip";
          result.detail = "module not present in this dsh install";
        } else {
          result.status = "error";
          result.detail = `module file not found (${t.pkg})`;
        }
        results.push(result);
        continue;
      }
      const before = readText(t.file);

      if (opts.check) {
        // Verify what is on disk right now — never the would-be result.
        const ok = t.expect(before);
        result.status = ok ? "present" : "missing";
        if (!ok) result.detail = "patch is not applied";
        try {
          syntaxCheck(before, t.name);
          checkBindings(before, t.name);
        } catch (error) {
          result.status = "missing";
          result.detail = error instanceof Error ? error.message : String(error);
        }
        results.push(result);
        continue;
      }

      let patchResult;
      try {
        patchResult = t.patch(before);
      } catch (error) {
        result.status = "error";
        result.detail = error instanceof Error ? error.message : String(error);
        results.push(result);
        continue;
      }
      const { src: after, changed, note } = patchResult;
      if (note) result.detail = note;

      if (changed) {
        syntaxCheck(after, t.name);
        checkBindings(after, t.name);
        if (!fs.existsSync(`${t.file}.orig`)) fs.copyFileSync(t.file, `${t.file}.orig`);
        fs.writeFileSync(t.file, after);
        result.changed = true;
        result.status = "patched";
      } else {
        result.status = t.expect(after) ? "already" : "error";
        if (result.status === "error") result.detail = "patch reported no change but the marker is missing";
      }
      results.push(result);
    } catch (error) {
      result.status = "error";
      result.detail = error instanceof Error ? error.message : String(error);
      results.push(result);
    }
  }

  const failed = results.filter((r) => r.status === "error" || r.status === "missing");

  if (opts.json) {
    console.log(JSON.stringify({ dshVersion: dshPkg.version, root: dshRoot, check: opts.check, results, ok: failed.length === 0 }, null, 2));
  } else if (!opts.quiet) {
    console.log(`patch-dsh: dsh ${dshPkg.version} at ${dshRoot}`);
    for (const r of results) {
      const label = r.status.padEnd(8);
      console.log(`  ${label} ${r.target.padEnd(11)} ${r.detail ? r.detail : path.basename(path.dirname(path.dirname(r.file ?? "")))}`);
      if (r.status === "error" && r.detail.includes("anchor")) {
        console.log("           the installed dsh changed its internals; set DSH_VERSION to a tested release");
        console.log("           (see README: DSH_VERSION) or update termux-verify/patch-dsh.mjs");
      }
    }
    if (!failed.length) console.log("patch-dsh: all patches in place");
  }

  process.exit(failed.length === 0 ? 0 : 1);
}

try {
  main();
} catch (error) {
  if (error instanceof PatchError) {
    console.error(`patch-dsh: error: ${error.message}`);
    process.exit(2);
  }
  throw error;
}
