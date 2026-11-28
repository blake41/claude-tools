# cass

[cass](https://github.com/Dicklesworthstone/coding_agent_session_search) (coding_agent_session_search) is a
third-party CLI and TUI that indexes and searches the session histories of coding agents (Claude Code, Codex,
and others). Shipyard's `cass` skill and the eval playbook use it to find past sessions. It replaced the `/recall` skill. The session-explorer app is kept and is separate from this.

This folder holds only the installer and these notes. It does **not** vendor the cass source: cass ships
prebuilt release binaries, and a full clone is hundreds of MB of Rust build output plus history.

## Install

```bash
./cass/install.sh
```

Installs the pinned release (see `VERSION` in the script) to `~/.local/bin/cass`. It downloads the
archive from GitHub Releases, verifies the `.sha256`, and checks that the binary reports the pinned version.
A newer installed version is left alone unless you pass `--force`.

Supported: macOS arm64, Linux amd64, Linux arm64. There is no Intel macOS build.

Check:

```bash
cass --version
```

## Upgrade

```bash
cass upgrade --check            # print current vs latest, exit 1 if outdated
cass upgrade --force --yes      # install the latest (cass's own checksum-verified installer)
```

`--force` is needed because cass caches its update check for an hour. After upgrading, bump `VERSION` in
`install.sh` so a fresh machine gets the same version.

## Keep the index fresh (cass 0.11.0 fix)

```bash
./cass/install-incremental.sh           # write and load the launchd job (macOS)
./cass/install-incremental.sh --print   # show the plist only
```

The job that `cass schedule install` creates runs `cass index --background`. In 0.11.0 that
run is silent for longer than the 300 s stall limit on a large archive, so cass aborts it with
exit 70 on every run and the index goes stale (upstream issue
[#581](https://github.com/Dicklesworthstone/coding_agent_session_search/issues/581)). This script
installs a job that runs `cass index` directly every 15 minutes, with a 1500 s stall limit and
CPU and memory caps. It refreshes the lexical index only, so `cass search --semantic` is not kept
current. Use this instead of `cass schedule install` on 0.11.0.

## Not handled by `tools/install.sh`

`cass` is a binary download, not a script symlink, so it has its own installer. See shipyard
`DEPENDENCIES.md` (the `cass` item) for when an agent needs it.
