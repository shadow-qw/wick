import { createHash } from 'node:crypto';
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

// Local rebuilds replace an artifact under the same filename. Recompute
// the manifest from disk, never from a previous build or its sidecars.
export function writeReleaseChecksums(dir, version) {
  const names = [`Wick-${version}-arm64.dmg`, `ai-turn-meter-${version}.tar.gz`, 'ai-turn-meter.vsix'];
  const lines = names.filter(name => existsSync(join(dir, name))).map(name => {
    const hash = createHash('sha256').update(readFileSync(join(dir, name))).digest('hex');
    return `${hash}  ${name}\n`;
  });
  const target = join(dir, 'SHA256SUMS.txt');
  const tmp = `${target}.${process.pid}.tmp`;
  writeFileSync(tmp, lines.join(''));
  renameSync(tmp, target);
}
