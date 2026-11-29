// Runs inside Termux on Android. Usage: node checks.mjs <path to dsh/package.json>
// Prints one line per check: "CHECK <name> PASS|FAIL <detail>".
//
// The fs-create-file check is the one that matters most on Android: it asks
// dsh's own filesystem service to create a NEW file, which publishes with
// link(2). Android refuses link() for untrusted apps (EACCES), so this fails
// with FS_IO_ERROR unless termux-verify/patch-dsh.mjs has been applied.
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { execFileSync, spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { link, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { nodeBin } from './node-bin.mjs';

const dshPkg = process.argv[2];
const dshRoot = dirname(dshPkg);
const req = createRequire(dshPkg);

const report = (name, status, detail = '') =>
  console.log(`CHECK ${name} ${status} ${String(detail).split('\n')[0]}`);

async function check(name, fn) {
  try {
    const detail = await fn();
    report(name, 'PASS', detail ?? '');
  } catch (e) {
    report(name, 'FAIL', e && e.message ? e.message : String(e));
  }
}

await check('node-version', () => `${process.version} platform=${process.platform} arch=${process.arch}`);

// dsh declares an engine floor (0.2.2 needs >= 24.9.0). npm only warns, so a
// too-old Node installs "fine" and then fails at odd places. Report, don't block:
// install-termux.sh installs Termux's nodejs (24/26), which satisfies it.
await check('node-engine', () => {
  const engines = JSON.parse(readFileSync(dshPkg, 'utf8')).engines ?? {};
  const want = engines.node ?? '(none declared)';
  const major = Number(process.versions.node.split('.')[0]);
  const minor = Number(process.versions.node.split('.')[1]);
  const m = /^>=\s*(\d+)\.(\d+)/.exec(want);
  if (m) {
    const [needMajor, needMinor] = [Number(m[1]), Number(m[2])];
    if (major < needMajor || (major === needMajor && minor < needMinor)) {
      throw new Error(`requires node ${want}, running ${process.version} — upgrade with: pkg install -y nodejs`);
    }
  }
  return `requires ${want}, running ${process.version}`;
});

await check('node-pty-spawn', () => new Promise((resolve, reject) => {
  const pty = req('node-pty');
  const sh = process.env.PREFIX ? `${process.env.PREFIX}/bin/sh` : '/bin/sh';
  const p = pty.spawn(sh, ['-c', 'echo PTY_OK'], { cwd: process.env.HOME, env: process.env });
  let buf = '';
  const timer = setTimeout(() => reject(new Error(`timeout, output so far: ${buf}`)), 20000);
  p.onData((d) => { buf += d; });
  p.onExit(() => {
    clearTimeout(timer);
    buf.includes('PTY_OK') ? resolve('PTY_OK') : reject(new Error(`no PTY_OK, output: ${buf}`));
  });
}));

await check('koffi-libc-call', () => {
  let koffi;
  try {
    koffi = req('koffi');
  } catch (error) {
    // koffi 3.x cannot be built on Android: cnoke spawns process.execPath to run
    // a .cjs file, and on Termux process.execPath is the dynamic linker
    // ("has bad ELF magic"). It is not required to boot dsh; termux-verify/
    // fix-flock.sh replaces the only feature dsh used it for (session locking).
    if (process.platform === 'android') return 'absent on Android (expected; fix-flock.sh covers locking)';
    throw error;
  }
  const libc = koffi.load(process.platform === 'android' ? 'libc.so' : 'libc.so.6');
  const strlen = libc.func('size_t strlen(const char *s)');
  const n = strlen('abcd');
  if (n !== 4) throw new Error(`strlen returned ${n}`);
  return 'strlen("abcd")=4';
});

await check('sharp-render', async () => {
  const sharp = req('sharp');
  const buf = await sharp({ create: { width: 4, height: 4, channels: 3, background: '#ff0000' } }).png().toBuffer();
  if (!buf.length) throw new Error('empty PNG');
  return `png_bytes=${buf.length}`;
});

// dsh's glob/grep tools use @vscode/ripgrep via @deepseek-ai/dsh-tool-fs-search.
let rgPath;
await check('ripgrep-resolve', async () => {
  const fsSearchPkg = req.resolve('@deepseek-ai/dsh-tool-fs-search/package.json');
  const fromFsSearch = createRequire(fsSearchPkg);
  const entry = fromFsSearch.resolve('@vscode/ripgrep');
  const mod = await import(pathToFileURL(entry).href);
  rgPath = mod.rgPath;
  return rgPath;
});

await check('ripgrep-run', () => {
  if (!rgPath) throw new Error('rgPath unavailable (see ripgrep-resolve)');
  const out = execFileSync(rgPath, ['--version']).toString().split('\n')[0];
  return out;
});

// Informational: shows whether this platform really refuses hard links, which
// is the whole reason for the publication patches.
await check('hardlink-semantics', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-check-link-'));
  try {
    await writeFile(join(dir, 'a'), 'x');
    try {
      await link(join(dir, 'a'), join(dir, 'b'));
      return `link() works on ${process.platform}: rename fallback not needed here`;
    } catch (error) {
      return `link() refused (${error.code ?? error.message}): rename fallback required`;
    }
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

// The three publication patches, verified by the patcher itself so that this
// stays in sync with termux-verify/patch-dsh.mjs.
await check('dsh-patches', () => {
  const script = fileURLToPath(new URL('./patch-dsh.mjs', import.meta.url));
  const res = spawnSync(nodeBin(), [script, '--check', '--json', '--root', dshRoot], {
    encoding: 'utf8',
    timeout: 60000,
  });
  let parsed;
  try {
    parsed = JSON.parse(res.stdout);
  } catch {
    throw new Error(`patcher did not return JSON: ${(res.stderr || res.stdout || '').split('\n')[0]}`);
  }
  const bad = parsed.results.filter((r) => r.status === 'missing' || r.status === 'error');
  if (bad.length) {
    throw new Error(bad.map((r) => `${r.target}: ${r.detail || r.status}`).join('; '));
  }
  return `session, attachment, fs-local, shebang OK (dsh ${parsed.dshVersion})`;
});

// Functional test through dsh's real fs service: create a brand new file.
await check('fs-create-file', async () => {
  const fsLocalPkg = req.resolve('@deepseek-ai/dsh-fs-local/package.json');
  const fromFsLocal = createRequire(fsLocalPkg);
  const mod = await import(pathToFileURL(fromFsLocal.resolve('@deepseek-ai/dsh-fs-local')).href);
  const { Context } = await import(pathToFileURL(fromFsLocal.resolve('@deepseek-ai/cordis')).href);
  const LocalFileSystem = mod.default ?? mod.LocalFileSystem;
  if (!LocalFileSystem) throw new Error('dsh-fs-local exports no LocalFileSystem');

  const ctx = new Context();
  const dir = await mkdtemp(join(tmpdir(), 'dsh-check-fs-'));
  try {
    const svc = new LocalFileSystem(ctx, { cwd: dir, diffBasisMaxBytes: 1 << 20 });
    const target = { targetKey: join(dir, 'created.txt'), displayPath: 'created.txt' };
    const result = await svc.writeText(target, 'termux ok\n', { kind: 'createIfAbsent' });
    const text = await readFile(target.targetKey, 'utf8');
    if (result.operation !== 'create') throw new Error(`operation=${result.operation}`);
    if (text !== 'termux ok\n') throw new Error(`content=${JSON.stringify(text)}`);
    return 'new file created and read back';
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
