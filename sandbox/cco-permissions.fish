# cco-permissions — Launch Claude Code inside a Seatbelt sandbox
# Source this file from ~/.config/fish/config.fish:
#   source ~/Documents/Development/tools/sandbox/cco-permissions.fish
#
# Dependencies:
#   - claude-sandbox (symlinked to ~/.local/bin/)
#   - sandbox-request (symlinked to ~/.local/bin/)
#   - dirs file (tools/sandbox/dirs)
#   - ab (for browser preflight, optional)
#   - cmux (for session auto-resume via $CMUX_PANEL_ID, optional)
#
# Flags (consumed here, not forwarded to claude):
#   --no-sandbox    Skip Seatbelt entirely — run `claude` directly with the
#                   usual CCO_SESSION_ID / cmux auto-resume / browser preflight
#                   still in place. Use when the sandbox is getting in the way
#                   of an exploratory session.
#
# Env (optional):
#   CCO_FASTWRAP_DISABLE=1  Launch through cmux's stock claude shim instead of
#                           cco-cmux-claude.
#   CCO_STARTUP_TRACE=0     Turn off the startup trace. On by default: timestamps go to
#                           ~/.cmux/cco-startup-trace.log (see __cco_trace) and claude gets
#                           --debug-file /tmp/cco-startup-debug-<session>-<epoch>.log.

function cco-permissions
    # Pull out our own flags before touching $argv further.
    set -l skip_sandbox false
    if contains -- --no-sandbox $argv
        set skip_sandbox true
        set argv (string match -v -- --no-sandbox $argv)
    end

    # Parse --resume/--continue from argv so we can track the resumed session
    # id for CCO_SESSION_ID and the sandbox-expansion restart loop below.
    set -l session_id ""
    set -l has_resume_flag false
    set -l prev ""
    for i in $argv
        if test "$prev" = "--resume"; or test "$prev" = "--continue"
            set session_id $i
            set has_resume_flag true
            break
        end
        set prev $i
    end

    # Auto-resume is handled by cmux's autoResumeAgentSessions: it types
    # `claude --resume <id>`, which the `claude` fish function (defined below)
    # intercepts and routes through cco-permissions. Manual invocation of
    # cco-permissions always starts a fresh session unless --resume is explicit.
    set -l extra_args

    if test -z "$session_id"
        set session_id (head -c 4 /dev/urandom | xxd -p)
    end

    set -l trace_args
    if test "$CCO_STARTUP_TRACE" != 0
        set -l debug_file /tmp/cco-startup-debug-$session_id-(date +%s).log
        set trace_args --debug-file $debug_file
        set -l mode sandboxed
        $skip_sandbox; and set mode no-sandbox
        __cco_trace $session_id enter "mode=$mode load="(sysctl -n vm.loadavg | string trim -c '{} ' | string replace -a ' ' ',')" debug=$debug_file"
    end

    # Ensure browser is ready before entering sandbox
    if command -q ab
        __cco_trace $session_id ab-ensure-start
        if not __cco_ab_ensure_wait $session_id
            echo "Browser not ready. Starting claude without it. Run 'ab heal' to recover." >&2
        end
        __cco_trace $session_id ab-ensure-done
    end

    set -gx CCO_SESSION_ID $session_id

    # Persist the chosen mode so a later auto-resume (cmux's
    # autoResumeAgentSessions, via the claude() interceptor below) can boot
    # back into the same mode instead of always forcing sandboxed.
    set -l mode_dir ~/.cmux/claude-sessions/mode
    mkdir -p $mode_dir
    if $skip_sandbox
        echo "no-sandbox" >$mode_dir/$session_id
    else
        echo "sandboxed" >$mode_dir/$session_id
    end

    if not contains $HOME/.local/bin $PATH
        set -x PATH $HOME/.local/bin $PATH
    end

    # Inside cmux, launch through cco-cmux-claude: cmux's claude wrapper with the
    # --resume transcript lookup fixed. It falls back to the stock shim by itself.
    set -l claude_cmd claude
    if set -q CMUX_SURFACE_ID; and command -q cco-cmux-claude
        set claude_cmd cco-cmux-claude
    end

    # --no-sandbox: skip Seatbelt + the expansion loop entirely.
    # Everything else (CCO_SESSION_ID, auto-resume, --dangerously-skip-permissions)
    # stays in place.
    if $skip_sandbox
        # Tell the statusline we're NOT in seatbelt. Without this it falls
        # back to "is CCO_SESSION_ID set?" which is true in both modes and
        # would show the lock icon misleadingly.
        set -gx CCO_SANDBOX_OFF 1
        # `command` bypasses the claude() interceptor function below — bare
        # `claude` would re-enter it (CMUX_SURFACE_ID + --resume) and recurse
        # through cco-permissions forever. The sandboxed path is immune only
        # because claude-sandbox execvp's the binary directly.
        __cco_trace $session_id exec
        command $claude_cmd --dangerously-skip-permissions $trace_args $extra_args $argv
        set -e CCO_SESSION_ID
        set -e CCO_SANDBOX_OFF
        return
    end

    # Build sandbox args from dirs file
    # Use the same directory as this script (tools/sandbox/)
    set -l dirs_file ~/Documents/Development/tools/sandbox/dirs
    set -l sandbox_args
    while read -l dir
        test -z "$dir"; and continue
        string match -q '#*' $dir; and continue
        set dir (string replace '~' $HOME $dir)
        if string match -q '*:ro' $dir
            set -a sandbox_args --read-only (string replace ':ro' '' $dir)
        else
            set -a sandbox_args --write (string replace ':rw' '' $dir)
        end
    end <$dirs_file

    # Claude's own config (always writable)
    set -a sandbox_args --write $HOME/.claude
    set -a sandbox_args --write $HOME/.claude.json

    # Session-level extra paths (added via sandbox-request + restart loop)
    set -l session_extra_args

    while true
        __cco_trace $session_id exec
        claude-sandbox $sandbox_args $session_extra_args -- $claude_cmd --dangerously-skip-permissions $trace_args $extra_args $argv

        # Check for sandbox expansion requests
        set -l request_file /tmp/sandbox-expand-request-$session_id
        if not test -f $request_file
            break # normal exit, no expansion requested
        end

        echo ""
        echo "━━━ Sandbox expansion requested ━━━"
        while read -l line
            set -l mode (echo $line | cut -d' ' -f1)
            set -l path (echo $line | cut -d' ' -f2-)
            if test "$mode" = "--ro"
                echo "  Read-only: $path"
            else
                echo "  Read-write: $path"
            end
        end <$request_file

        read -P "Allow? [y = permanent / s = session only / n = deny] " -l answer
        # Default to permanent (empty input = y)
        if test -z "$answer"
            set answer y
        end
        if test "$answer" = "n"
            echo "Denied. Exiting."
            rm -f $request_file
            break
        end

        # Add requested paths to session args, ensuring dirs exist for Seatbelt subpath rules
        while read -l line
            set -l mode (echo $line | cut -d' ' -f1)
            set -l path (echo $line | cut -d' ' -f2-)
            if test "$mode" = "--ro"
                set -a session_extra_args --read-only $path
                if test "$answer" = "y"
                    echo $path:ro >>$dirs_file
                end
            else
                # Ensure it's a directory so Seatbelt uses subpath (recursive) not literal (single file)
                if test -f $path
                    rm -f $path
                end
                if not test -d $path
                    mkdir -p $path
                end
                set -a session_extra_args --write $path
                if test "$answer" = "y"
                    echo $path >>$dirs_file
                end
            end
        end <$request_file
        rm -f $request_file

        # Resume the same session
        set extra_args --resume $session_id
        echo "Restarting session with expanded sandbox..."
        echo ""
    end

    set -e CCO_SESSION_ID
end

# Startup trace, on unless CCO_STARTUP_TRACE=0: "<epoch> <session-id> <point> [detail]"
# lines in ~/.cmux/cco-startup-trace.log. Points: enter (mode, load average, debug-file
# path), ab-ensure-start, ab-ensure-done, exec (just before claude launches),
# wrapper-done (cco-cmux-claude, when cmux's wrapper execs claude), session-start and
# prompt-submit (hooks in ~/.claude/settings.json).
# At boot, cmux restores tabs before the ab-server launchd job is serving.
# Retry `ab ensure` until it answers or CCO_AB_WAIT_SECS (default 60) passes.
# Extra trace points: ab-ensure-fail (first failed attempt, with its exit code and last
# line of output), ab-ensure-ok (attempt count), ab-ensure-timeout (attempt count, last
# error, launchd state of com.clay.ab-server, and the pid in ab-server.pid with its
# command name — a pid file left over from before a reboot can point at an unrelated
# process, which makes the daemon refuse to start).
function __cco_ab_ensure_wait --argument-names session_id
    set -l budget 60
    set -q CCO_AB_WAIT_SECS; and set budget $CCO_AB_WAIT_SECS
    set -l deadline (math (date +%s) + $budget)
    set -l announced false
    set -l attempts 0
    set -l last_err ""
    while true
        set attempts (math $attempts + 1)
        set -l out (ab ensure 2>&1)
        set -l rc $status
        if test $rc -eq 0
            __cco_trace $session_id ab-ensure-ok "attempts=$attempts"
            return 0
        end
        set last_err (string replace -ra '\e\[[0-9;]*m' '' -- $out[-1] | string trim)
        test $attempts -eq 1; and __cco_trace $session_id ab-ensure-fail "rc=$rc err=$last_err"
        if test (date +%s) -ge $deadline
            set -l lstate (launchctl print gui/(id -u)/com.clay.ab-server 2>&1 | string match -r '^\t(?:state|runs|last exit code) = .*' | string trim | string join ',')
            set -l pidfile $HOME/.agent-browser/ab-server.pid
            set -l pid_info none
            if test -f $pidfile
                set -l p (string trim < $pidfile)
                set pid_info "pid=$p comm="(ps -p $p -o comm= 2>/dev/null | string trim)
            end
            __cco_trace $session_id ab-ensure-timeout "attempts=$attempts err=$last_err launchd=[$lstate] pidfile=[$pid_info]"
            return 1
        end
        if not $announced
            echo "Waiting for ab-server (up to "$budget"s)..." >&2
            set announced true
        end
        sleep 2
    end
end

function __cco_trace --argument-names session_id point detail
    test "$CCO_STARTUP_TRACE" = 0; and return 0
    printf '%s %s %s %s\n' (/usr/bin/perl -MTime::HiRes=time -e 'printf q(%.3f), time') $session_id $point "$detail" >>$HOME/.cmux/cco-startup-trace.log 2>/dev/null
end

# Intercept `claude --resume <id>` typed by cmux's autoResumeAgentSessions so
# restored sessions boot back into whichever mode (sandboxed or --no-sandbox)
# they were last launched with. Falls through to the real binary for all
# other invocations (non-cmux, no resume flag, etc.).
# claude-sandbox uses execvp internally so this function is never re-entered.
function claude
    if test -n "$CMUX_SURFACE_ID"; and test (count $argv) -gt 0
        for i in (seq 1 (count $argv))
            set -l flag $argv[$i]
            if test "$flag" = --resume -o "$flag" = -r -o "$flag" = --continue -o "$flag" = -c
                # Pass the resume flag + session ID to cco-permissions, restoring
                # whatever mode (sandboxed / --no-sandbox) that session id was
                # last explicitly launched with — see Task 2 in
                # HANDOFF-sandbox-mode-persistence.md for why this can't
                # distinguish cmux auto-resume from a bare manual resume (both
                # are byte-identical at the shell level), and why that's fine.
                set -l next (math $i + 1)
                set -l resume_id ""
                if test $next -le (count $argv)
                    set resume_id $argv[$next]
                end
                set -l resume_extra
                set -l mode_file ~/.cmux/claude-sessions/mode/$resume_id
                if test -f $mode_file
                    if test (cat $mode_file) = "no-sandbox"
                        set resume_extra --no-sandbox
                    end
                end
                if test -n "$resume_id"
                    cco-permissions $resume_extra $flag $resume_id
                else
                    cco-permissions $resume_extra $flag
                end
                return
            end
        end
    end
    command claude $argv
end
