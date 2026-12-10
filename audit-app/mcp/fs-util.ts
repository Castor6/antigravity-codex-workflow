import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export function expandTilde(input: string): string {
  const home = os.homedir();
  if (input === '~') return home;
  if (input.startsWith('~/') || input.startsWith('~\\')) return path.join(home, input.slice(2));
  return input;
}

/** Reads a regular file of at most `maxBytes`; returns null when it is missing, special or too large. */
export function readSmallFile(p: string, maxBytes: number): Buffer | null {
  try {
    const st = fs.lstatSync(p);
    if (!st.isFile() || st.size > maxBytes) return null;
    return fs.readFileSync(p);
  } catch {
    return null;
  }
}

export function stripBom(text: string): string {
  return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
}

/**
 * Replaces `filePath` atomically: a same-directory temp file (mode 0600) is written,
 * fsynced and renamed over the target. Creates the parent directory (0700) if needed.
 */
export function writeFileAtomic(filePath: string, text: string): void {
  const dir = path.dirname(filePath);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const tmp = path.join(dir, `.${path.basename(filePath)}.${process.pid}.${crypto.randomBytes(6).toString('hex')}.tmp`);
  let fd: number | null = null;
  try {
    fd = fs.openSync(tmp, 'wx', 0o600);
    fs.writeFileSync(fd, text, 'utf8');
    fs.fsyncSync(fd);
    fs.closeSync(fd);
    fd = null;
    try {
      fs.renameSync(tmp, filePath);
    } catch (err) {
      // Windows can transiently refuse renames over a file another process has open.
      if (process.platform !== 'win32') throw err;
      fs.copyFileSync(tmp, filePath);
      fs.rmSync(tmp, { force: true });
    }
  } catch (err) {
    if (fd !== null) fs.closeSync(fd);
    fs.rmSync(tmp, { force: true });
    throw err;
  }
}
