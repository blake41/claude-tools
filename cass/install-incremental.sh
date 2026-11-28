#!/usr/bin/env bash
# Install the cass incremental-index launchd job with the cass 0.11.0 stall fix (macOS).
#
#   ./cass/install-incremental.sh           # write the plist and (re)load the job
#   ./cass/install-incremental.sh --print   # print the plist, change nothing
#
# Why this exists: in cass 0.11.0, the job `cass schedule install` creates runs
# `cass index --background`. On a large archive that run is silent for longer than the
# 300 s stall limit, so cass aborts it with exit 70 ("index-stalled") on every run and
# the lexical index never refreshes (upstream:
# https://github.com/Dicklesworthstone/coding_agent_session_search/issues/581). The first
# `--background` run that does finish takes about 20 minutes of semantic catch-up, which
# is too heavy for a 15-minute job.
#
# The fix is to run `cass index` directly (lexical only, about 50 s on a 2.3M-message
# archive), raise the stall limit to 1500 s, and cap the indexer's CPU and memory.
# Semantic search is not refreshed by this job.
set -euo pipefail

[ "$(uname -s)" = "Darwin" ] || { echo "error: macOS only (launchd). On Linux, run 'cass index' from cron or a systemd timer with the same env." >&2; exit 1; }

CASS="${CASS_BIN:-$HOME/.local/bin/cass}"
DATA_DIR="${CASS_DATA_DIR:-$HOME/Library/Application Support/com.coding-agent-search.coding-agent-search}"
LABEL="com.dicklesworthstone.cass.incremental"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$DATA_DIR/schedule/incremental.log"

render() {
cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$CASS</string>
    <string>--color=never</string>
    <string>index</string>
    <string>--no-progress-events</string>
    <string>--data-dir</string>
    <string>$DATA_DIR</string>
    <string>--json</string>
  </array>
  <key>StartInterval</key><integer>900</integer>
  <key>RunAtLoad</key><false/>
  <key>Nice</key><integer>15</integer>
  <key>ProcessType</key><string>Standard</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>CASS_INDEX_NO_PROGRESS_EVENTS</key><string>1</string>
    <key>CASS_INDEX_STALL_ABORT_SECS</key><string>1500</string>
    <key>CASS_RESPONSIVENESS_MAX_RSS_BYTES</key><string>8589934592</string>
    <key>CASS_RESPONSIVENESS_MAX_INFLIGHT_BYTES</key><string>536870912</string>
    <key>CASS_RESPONSIVENESS_MAX_WORKERS</key><string>2</string>
    <key>CASS_TANTIVY_MAX_WRITER_THREADS</key><string>2</string>
    <key>CASS_TANTIVY_REBUILD_WORKERS</key><string>2</string>
    <key>CASS_TANTIVY_REBUILD_PAGE_PREP_WORKERS</key><string>1</string>
  </dict>
</dict>
</plist>
EOF
}

if [ "${1:-}" = "--print" ]; then render; exit 0; fi

[ -x "$CASS" ] || { echo "error: $CASS not found. Run ./cass/install.sh first." >&2; exit 1; }
mkdir -p "$DATA_DIR/schedule" "$HOME/Library/LaunchAgents"
render > "$PLIST"
plutil -lint "$PLIST" >/dev/null

uid="$(id -u)"
launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$uid" "$PLIST"
echo "installed $LABEL: runs 'cass index' every 15 min; log at $LOG"
echo "check: launchctl print gui/$uid/$LABEL | grep -E 'state|last exit'; tail \"$LOG\""
