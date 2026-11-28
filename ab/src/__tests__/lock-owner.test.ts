import { describe, expect, test } from "bun:test";
import { pidIsAbDaemon } from "../lock-owner";

const daemonLine = "54363 /Users/blake/.bun/bin/bun run /Users/blake/Documents/Development/tools/ab/src/daemon.ts";

describe("pidIsAbDaemon", () => {
  test("a bun process running daemon.ts is the daemon", () => {
    expect(pidIsAbDaemon(54363, () => daemonLine)).toBe(true);
  });

  test("a relative daemon.ts path (integration tests) counts too", () => {
    expect(pidIsAbDaemon(9, () => "9 bun run src/daemon.ts")).toBe(true);
  });

  test("a pid that was reused by an unrelated process is not the daemon", () => {
    // Finder holds 1056 here, but only daemon.ts lines are listed, so it is absent.
    expect(pidIsAbDaemon(1056, () => daemonLine)).toBe(false);
  });

  test("a different program's daemon.ts is not the ab daemon", () => {
    expect(pidIsAbDaemon(77, () => "77 /usr/bin/python3 other/daemon.ts")).toBe(false);
  });

  test("a pid that is a prefix of another pid does not match it", () => {
    expect(pidIsAbDaemon(543, () => daemonLine)).toBe(false);
  });

  test("no daemon.ts process at all means not the daemon", () => {
    expect(pidIsAbDaemon(1056, () => "")).toBe(false);
  });

  test("an unreadable process table gives null, so the caller keeps the lock", () => {
    expect(pidIsAbDaemon(1056, () => null)).toBeNull();
  });
});
