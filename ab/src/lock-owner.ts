/**
 * Is `pid` an ab daemon (bun running daemon.ts), or an unrelated process that was
 * given the same pid after a reboot?
 *
 * The daemon's pid lockfile outlives a crash or reboot. `process.kill(pid, 0)` only
 * says some process has that pid, so a leftover `ab-server.pid` that now names Finder
 * made every new daemon refuse to start and launchd crash-looped it.
 *
 * Returns null when the process table cannot be read, so the caller can stay
 * conservative and keep the lock.
 */
export function pidIsAbDaemon(
  pid: number,
  listProcesses: () => string | null = pgrepDaemonLines,
): boolean | null {
  const raw = listProcesses();
  if (raw === null) return null;
  const prefix = `${pid} `;
  const line = raw.split("\n").find((l) => l.startsWith(prefix));
  return line !== undefined && /\bbun\b.*\bdaemon\.ts\b/.test(line);
}

/** "<pid> <command line>" lines for every process whose command line mentions daemon.ts. */
function pgrepDaemonLines(): string | null {
  try {
    const r = Bun.spawnSync(["/usr/bin/pgrep", "-lf", "--", "daemon.ts"], {
      stdout: "pipe",
      stderr: "ignore",
    });
    // pgrep exits 1 when nothing matches: the table was read and no daemon is running.
    if (r.exitCode === 0 || r.exitCode === 1) return r.stdout.toString();
    return null;
  } catch {
    return null;
  }
}
