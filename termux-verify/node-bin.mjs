// Finds the real `node` executable.
//
// On Android/Termux, process.execPath is NOT node: termux-exec re-execs every
// process through the system dynamic linker, so Node reports
// /system/bin/linker64 (or similar) as process.execPath. Spawning that with
// node flags fails with messages like
//
//     error: expected absolute path: "--check"
//     ... has bad ELF magic
//
// because the linker, not node, received the arguments. It also must never be
// written into a shebang.
//
// Order: $NODE_BIN, argv[0] when it names node, $PREFIX/bin/node, `node` on
// PATH, and finally process.execPath when it does not look like a linker.
// Every candidate is executed with -v before it is accepted.

import { execFileSync } from "node:child_process";
import path from "node:path";
import fs from "node:fs";

function works(candidate) {
  if (!candidate) return false;
  try {
    const out = execFileSync(candidate, ["-v"], { encoding: "utf8", timeout: 15000, stdio: ["ignore", "pipe", "pipe"] });
    return /^v\d+\./.test(out.trim());
  } catch {
    return false;
  }
}

function onPath(name) {
  for (const dir of (process.env.PATH ?? "").split(path.delimiter)) {
    if (!dir) continue;
    const p = path.join(dir, name);
    try {
      if (fs.existsSync(p)) return p;
    } catch {
      /* ignore */
    }
  }
  return null;
}

let cached;

export function nodeBin() {
  if (cached) return cached;
  // Only absolute paths are usable: the result is written into dsh's shebang.
  const absolute = (p) => {
    if (!p) return null;
    if (path.isAbsolute(p)) return p;
    return p.includes(path.sep) ? path.resolve(p) : onPath(p);
  };
  const candidates = [
    absolute(process.env.NODE_BIN),
    absolute(/(^|[\\/])node(-[\d.]+)?(\.exe)?$/i.test(process.argv0 ?? "") ? process.argv0 : null),
    process.env.PREFIX ? path.join(process.env.PREFIX, "bin", "node") : null,
    onPath("node"),
    /linker|ld-android|app_process/i.test(path.basename(process.execPath ?? "")) ? null : process.execPath,
  ];
  for (const c of candidates) {
    if (c && works(c)) {
      cached = c;
      return c;
    }
  }
  throw new Error(
    "cannot find a working node binary (tried: " + candidates.filter(Boolean).join(", ") + "). " +
      "Set NODE_BIN=/path/to/node.",
  );
}
