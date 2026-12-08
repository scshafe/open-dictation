#!/usr/bin/env bash
# Start scripts/mac-install.sh from another machine (a remote shell on the Mac).
#
# Signing works only in the logged-in desktop session, so a remote shell cannot
# run the build itself (errSecInternalComponent). This helper installs one
# LaunchAgent in the desktop session; `run` asks it to start the install and
# streams the outcome back. See docs/MAC-INSTALL.md.
#
# What a request can carry: a git ref, validated here and again in the job.
# Nothing else reaches the job: it runs this checkout's scripts/mac-install.sh
# with that value as a separate argument.
#
# Works with the bash 3.2 that macOS ships. Prints no identity, team, account
# or host name (the install script's own report is already filtered).
set -uo pipefail

LABEL=com.scshafe.opendictation.mac-install
APP_NAME="Open Dictation"
EXECUTABLE=OpenDictation
HELPER_EXIT_USAGE=2
HELPER_EXIT_NOT_INSTALLED=11
HELPER_EXIT_BUSY=12
HELPER_EXIT_NO_SESSION=13
HELPER_EXIT_LOST=14
MAX_WAIT=3600   # seconds `run` waits before it stops watching (the job goes on)

usage() {
  cat <<'EOF'
usage: scripts/mac-install-helper.sh install
       scripts/mac-install-helper.sh run [--ref <ref>] [--no-wait]
       scripts/mac-install-helper.sh status
       scripts/mac-install-helper.sh uninstall

  install     add the LaunchAgent to the desktop session (once per Mac)
  run         build, sign, install and relaunch Open Dictation there, and show
              the outcome; exits with the installer's exit code
              --ref <ref>   a pushed branch, tag or commit (default: fast-forward
                            the checkout's current branch)
              --no-wait     start it and return at once
  status      whether the helper is installed, a run is going, the last result
  uninstall   remove the LaunchAgent and its state (the app stays installed)

Exit codes are listed in docs/MAC-INSTALL.md.
EOF
}

# The whole body is in main, called on the last line: mac-install.sh --ref
# checks out another commit while this file may still be read by bash, and a
# function is parsed in full before it runs, so a replaced file cannot change
# what runs.
main() {
  local here root
  here=$(cd "$(dirname "$0")" && pwd)
  root=$(dirname "$here")
  local uid domain plist state req log result
  uid=$(id -u)
  domain="gui/$uid"
  plist="$HOME/Library/LaunchAgents/$LABEL.plist"
  state="$HOME/Library/Application Support/open-dictation-mac-install"
  req="$state/request"
  log="$state/log"
  result="$state/result"

  # ---- helpers ---------------------------------------------------------------

  tilde() {
    case $1 in
      "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
      *) printf '%s' "$1" ;;
    esac
  }

  fail() { # code message...
    local code=$1
    shift
    printf '%s\n' "$*" >&2
    exit "$code"
  }

  valid_ref() {
    case $1 in
      *..*|*//*|*/|*.lock|*@\{*) return 1 ;;
    esac
    printf '%s' "$1" | grep -E -q '^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$'
  }

  is_loaded() { launchctl print "$domain/$LABEL" >/dev/null 2>&1; }

  job_running() {
    launchctl print "$domain/$LABEL" 2>/dev/null | grep -q 'state = running'
  }

  no_session_message() {
    cat >&2 <<'EOF'
Cannot reach the Mac's desktop session.
The helper runs inside the logged-in user's desktop session. Nobody is logged in
at the Mac (or it is asleep, or at the login window). Log in at the Mac, keep it
awake, then try again.
EOF
  }

  ensure_state() {
    (umask 077 && mkdir -p "$state") || fail "$HELPER_EXIT_USAGE" "cannot create the state folder"
    chmod 700 "$state"
  }

  xml_escape() {
    printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
  }

  # ---- install / uninstall ---------------------------------------------------

  do_install() {
    [ "$(uname)" = Darwin ] || fail "$HELPER_EXIT_USAGE" "install runs on the Mac."
    [ -f "$here/mac-install.sh" ] || fail "$HELPER_EXIT_USAGE" "scripts/mac-install.sh is missing next to this script."
    ensure_state
    mkdir -p "$(dirname "$plist")"
    local self
    self="$here/mac-install-helper.sh"
    (
      umask 077
      cat >"$plist.new" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$(xml_escape "$self")</string>
    <string>job</string>
  </array>
  <key>RunAtLoad</key>
  <false/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>$(xml_escape "$state")/launchd.log</string>
  <key>StandardErrorPath</key>
  <string>$(xml_escape "$state")/launchd.log</string>
</dict>
</plist>
EOF
    ) || fail "$HELPER_EXIT_USAGE" "cannot write the LaunchAgent"
    if command -v plutil >/dev/null 2>&1 && ! plutil -lint -s "$plist.new" >/dev/null 2>&1; then
      rm -f "$plist.new"
      fail "$HELPER_EXIT_USAGE" "the LaunchAgent file did not validate (unusual characters in the checkout path?)"
    fi
    mv -f "$plist.new" "$plist"
    # Idempotent: drop an earlier copy of the job, then load this one.
    launchctl bootout "$domain/$LABEL" >/dev/null 2>&1 || true
    if ! launchctl bootstrap "$domain" "$plist" 2>"$state/launchctl.err"; then
      no_session_message
      exit "$HELPER_EXIT_NO_SESSION"
    fi
    echo "installed: one LaunchAgent ($LABEL)"
    echo "  file:     $(tilde "$plist")"
    echo "  runs:     $(tilde "$self") job, only when asked, from this checkout"
    echo "  state:    $(tilde "$state")"
    echo "macOS may show it as a new background item (System Settings > General > Login Items)."
    echo "Start an install with: scripts/mac-install-helper.sh run"
  }

  do_uninstall() {
    launchctl bootout "$domain/$LABEL" >/dev/null 2>&1 || true
    rm -f "$plist" "$plist.new"
    rm -rf "$state"
    echo "removed the LaunchAgent and its state folder"
    echo "the app itself stays: delete ~/Applications/$APP_NAME.app to remove it"
  }

  # ---- status ----------------------------------------------------------------

  do_status() {
    if [ -f "$plist" ]; then echo "installed: yes"; else echo "installed: no"; fi
    if is_loaded; then echo "loaded:    yes (desktop session reachable)"; else echo "loaded:    no"; fi
    if [ -f "$req" ] && job_running; then
      echo "running:   yes"
    elif [ -f "$req" ]; then
      echo "running:   a request is waiting or stale"
    else
      echo "running:   no"
    fi
    if [ -f "$result" ]; then
      local exitcode finished line
      exitcode=$(sed -n 's/^exit=//p' "$result" | head -1)
      finished=$(sed -n 's/^finished=//p' "$result" | head -1)
      line=$(sed -n 's/^result=//p' "$result" | head -1)
      echo "last run:  exit ${exitcode:-?} at ${finished:-?}"
      [ -z "$line" ] || echo "           $line"
    else
      echo "last run:  none yet"
    fi
    local app_state="not installed"
    if [ -d "$HOME/Applications/$APP_NAME.app" ]; then
      if pgrep -u "$uid" -x "$EXECUTABLE" >/dev/null 2>&1; then
        app_state="installed, running"
      else
        app_state="installed, not running"
      fi
    fi
    echo "app:       $app_state (~/Applications/$APP_NAME.app)"
  }

  # ---- run (from any shell) --------------------------------------------------

  do_run() {
    local ref="" wait=1
    while [ $# -gt 0 ]; do
      case "$1" in
        --ref) [ $# -ge 2 ] || fail "$HELPER_EXIT_USAGE" "--ref needs a value"; ref=$2; shift 2 ;;
        --no-wait) wait=0; shift ;;
        *) fail "$HELPER_EXIT_USAGE" "unknown argument for run: $1" ;;
      esac
    done
    if [ -n "$ref" ] && ! valid_ref "$ref"; then
      fail "$HELPER_EXIT_USAGE" "refused: --ref must be a plain branch, tag or commit name (letters, digits, . _ / -)."
    fi
    if [ ! -f "$plist" ] || ! is_loaded; then
      fail "$HELPER_EXIT_NOT_INSTALLED" "the helper is not installed (or not loaded): run scripts/mac-install-helper.sh install"
    fi
    ensure_state

    write_request() {
      ( set -o noclobber; umask 077
        printf 'ref=%s\n' "$ref" >"$req" ) 2>/dev/null
    }
    if ! write_request; then
      # A request file is left behind only while a run is going, or after a crash.
      if job_running || [ -z "$(find "$req" -mmin +1 2>/dev/null)" ]; then
        fail "$HELPER_EXIT_BUSY" "a run is already going: wait for it (scripts/mac-install-helper.sh status)."
      fi
      rm -f "$req"
      write_request || fail "$HELPER_EXIT_BUSY" "a run is already going."
    fi
    chmod 600 "$req"
    rm -f "$result"
    ( umask 077; : >"$log" )

    if ! launchctl kickstart "$domain/$LABEL" >/dev/null 2>"$state/launchctl.err"; then
      rm -f "$req"
      no_session_message
      exit "$HELPER_EXIT_NO_SESSION"
    fi
    echo "started in the desktop session (ref: ${ref:-current branch})"
    if [ "$wait" = 0 ]; then
      echo "not waiting: follow it with scripts/mac-install-helper.sh status"
      exit 0
    fi

    # Stream the log until the job writes its result.
    tail -n +1 -f "$log" &
    local tailpid=$!
    trap 'kill "$tailpid" 2>/dev/null; echo; echo "stopped watching; the job keeps going (status shows the result)"; exit 130' INT TERM
    local waited=0 idle=0
    while [ ! -f "$result" ]; do
      sleep 1
      waited=$((waited + 1))
      if [ ! -f "$req" ] && [ ! -f "$result" ]; then sleep 1; [ -f "$result" ] || break; fi
      if job_running; then idle=0; else idle=$((idle + 1)); fi
      if [ "$waited" -gt 20 ] && [ "$idle" -gt 5 ]; then break; fi
      if [ "$waited" -ge "$MAX_WAIT" ]; then
        kill "$tailpid" 2>/dev/null
        fail "$HELPER_EXIT_LOST" "gave up watching after $((MAX_WAIT / 60)) minutes; the job may still be going (status)."
      fi
    done
    sleep 1
    kill "$tailpid" 2>/dev/null
    wait "$tailpid" 2>/dev/null
    trap - INT TERM
    if [ ! -f "$result" ]; then
      rm -f "$req"
      fail "$HELPER_EXIT_LOST" "the job ended without a result (it was stopped or crashed). Check: $(tilde "$state")/launchd.log"
    fi
    local code
    code=$(sed -n 's/^exit=//p' "$result" | head -1)
    case $code in
      ''|*[!0-9]*) code=$HELPER_EXIT_LOST ;;
    esac
    exit "$code"
  }

  # ---- job (internal: runs in the desktop session) ---------------------------

  do_job() {
    export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
    umask 077
    ensure_state
    local ref="" key value rc orig line when

    finish_job() { # exit code, reason
      local code=$1 note=${2:-}
      [ -z "$note" ] || echo "RESULT: failed before the install started: $note" >>"$log"
      line=$(grep '^RESULT:' "$log" 2>/dev/null | tail -1)
      when=$(date '+%Y-%m-%d %H:%M')
      {
        printf 'exit=%s\n' "$code"
        printf 'finished=%s\n' "$when"
        printf 'result=%s\n' "$line"
      } >"$result.new"
      mv -f "$result.new" "$result"
      rm -f "$req"
      exit "$code"
    }

    [ -f "$req" ] || finish_job 2 "no request"
    while IFS= read -r line || [ -n "$line" ]; do
      key=${line%%=*}
      value=${line#*=}
      case $key in
        ref) ref=$value ;;
        *) finish_job 2 "unexpected content in the request" ;;
      esac
    done <"$req"
    if [ -n "$ref" ] && ! valid_ref "$ref"; then finish_job 2 "invalid ref in the request"; fi
    [ -f "$root/scripts/mac-install.sh" ] ||
      finish_job 2 "scripts/mac-install.sh is not in the checkout (it may be on another commit: check out main there)"

    cd "$root" || finish_job 2 "the checkout is gone"
    orig=$(git symbolic-ref --quiet --short HEAD 2>/dev/null || git rev-parse HEAD 2>/dev/null || true)

    # The app must not inherit the job's private umask.
    local args=()
    if [ -n "$ref" ]; then args+=(--ref "$ref"); fi
    (umask 022 && exec /bin/bash "$root/scripts/mac-install.sh" ${args[@]+"${args[@]}"}) >>"$log" 2>&1
    rc=$?
    # A run with --ref leaves the checkout on that commit: put it back.
    if [ -n "$ref" ] && [ -n "$orig" ]; then
      git checkout --quiet "$orig" >/dev/null 2>&1 || true
    fi
    finish_job "$rc"
  }

  # ---- dispatch --------------------------------------------------------------

  [ $# -ge 1 ] || { usage >&2; exit "$HELPER_EXIT_USAGE"; }
  local cmd=$1
  shift
  case "$cmd" in
    install) do_install ;;
    uninstall) do_uninstall ;;
    status) do_status ;;
    run) do_run "$@" ;;
    job) do_job ;;
    -h|--help) usage ;;
    *) fail "$HELPER_EXIT_USAGE" "unknown command: $cmd (install, run, status, uninstall)" ;;
  esac
}

main "$@"
