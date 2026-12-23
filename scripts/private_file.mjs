// Atomic private-file writes for operator scripts (B2-39).
// writeFileSync(path, data, {mode}) only applies the mode when creating a
// new file, so a pre-existing world-readable private JSON stayed loose,
// and a crash mid-write left a truncated file. Write to a 0600 temp file
// in the same directory, fsync, rename over the target (replacing any
// loose-permission inode), then chmod 0600 to be certain.
import { chmodSync, closeSync, fsyncSync, openSync, renameSync, unlinkSync, writeSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { randomBytes } from 'node:crypto';

export function writePrivateFileSync(path, text) {
  const directory = dirname(path);
  const temporary = join(
    directory,
    '.' + basename(path) + '.' + randomBytes(6).toString('hex') + '.tmp',
  );
  let fd;
  try {
    fd = openSync(temporary, 'wx', 0o600);
    // B3-61: loop until every byte is written.
    const bytes = Buffer.from(text);
    let written = 0;
    while (written < bytes.length) {
      written += writeSync(fd, bytes, written, bytes.length - written);
    }
    fsyncSync(fd);
    closeSync(fd);
    fd = undefined;
    renameSync(temporary, path);
    chmodSync(path, 0o600);
  } catch (error) {
    if (fd !== undefined) {
      try { closeSync(fd); } catch { /* already closed */ }
    }
    try { unlinkSync(temporary); } catch { /* temp may not exist */ }
    throw error;
  }
}

export function writePrivateJsonSync(path, value) {
  writePrivateFileSync(path, JSON.stringify(value));
}
