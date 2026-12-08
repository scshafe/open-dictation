#!/usr/bin/env bash
# Build a release Open Dictation.app on this Mac, sign it with a stable
# identity, install it to ~/Applications and relaunch it.
# Run from a checkout of this repository, in the logged-in desktop session:
# a Terminal window on the Mac, or scripts/mac-install-helper.sh from another
# machine (docs/MAC-INSTALL.md). A remote shell cannot sign.
#
# Works with the bash 3.2 that macOS ships. Everything printed is filtered:
# no signing identity, team id, account name, host name or home path, so the
# report is safe to paste into an issue of this public repository.
set -euo pipefail

# Exit codes (docs/MAC-INSTALL.md). 7 and 8 are unused, so the numbers match
# the phone installer this is modelled on.
EX_OK=0
EX_USAGE=2
EX_SOURCE=3   # dirty tree, git could not fetch, fast-forward or check out
EX_SETUP=4    # not a Mac, no Swift toolchain, no usable signing identity
EX_BUILD=5    # the build failed
EX_SIGNING=6  # signing failed, or cannot reach the login keychain
EX_INSTALL=9  # the running app would not stop, or the copy failed
EX_LAUNCH=10  # installed, but the app did not start

APP_NAME="Open Dictation"
EXECUTABLE=OpenDictation
IDENTITY_FILE=scripts/codesign-identity.local

usage() {
  cat <<'EOF'
usage: scripts/mac-install.sh [--ref <git ref>] [--no-pull] [--check]

  (default)     fetch and fast-forward the current branch, then build, sign,
                install to ~/Applications/Open Dictation.app and relaunch it
  --ref <ref>   build any pushed branch, tag or commit instead
  --no-pull     build the tree as it is (a dirty tree is allowed)
  --check       build with an ad-hoc signature only: no identity, no install,
                no launch (works in a remote shell)

Exit codes are listed in docs/MAC-INSTALL.md.
EOF
}

# The whole body is in main, called on the last line: --ref checks out another
# commit while bash is still reading this file, and a function is parsed in full
# before it runs, so a replaced file cannot change what runs.
main() {
  REF=""
  PULL=1
  CHECK=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --ref) [ $# -ge 2 ] || { usage >&2; exit "$EX_USAGE"; }; REF=$2; shift 2 ;;
      --no-pull) PULL=0; shift ;;
      --check) CHECK=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) echo "unknown argument: $1" >&2; usage >&2; exit "$EX_USAGE" ;;
    esac
  done
  if [ -n "$REF" ] && [ "$PULL" = 0 ]; then
    echo "--ref and --no-pull contradict each other: --ref changes the tree." >&2
    exit "$EX_USAGE"
  fi

  cd "$(dirname "$0")/.."

  LOG_DIR=${OD_INSTALL_LOG_DIR:-$HOME/Library/Caches/open-dictation-install}
  DEST_DIR=${OD_INSTALL_DIR:-$HOME/Applications}
  DEST="$DEST_DIR/$APP_NAME.app"
  BUILT=".build/$EXECUTABLE.app"
  SECRETS=""   # values to hide from anything printed; one per line

  # ---- reporting ---------------------------------------------------------------

  REPORT=""
  STEP=""
  STEP_T0=$SECONDS
  REASON=""
  COMMIT="unknown"
  STARTED=0
  ADHOC=0
  WAS_RUNNING=0

  add_secret() {
    [ "${#1}" -ge 3 ] || return 0
    SECRETS="$SECRETS$1"$'\n'
  }

  # Hide the home folder, the account and host names and the signing identity,
  # plus anything shaped like a certificate hash, a UUID or a team id.
  redact() {
    OD_HOME=$HOME OD_SECRETS="$SECRETS$(id -un)"$'\n'"$(hostname 2>/dev/null || true)"$'\n'"$(hostname -s 2>/dev/null || true)" \
      perl -pe '
        BEGIN {
          @s = grep { length($_) >= 3 } split /\n/, $ENV{OD_SECRETS};
          $h = $ENV{OD_HOME};
        }
        s/\Q$h\E/~/g if length $h > 1;
        for my $v (@s) { s/\Q$v\E/<hidden>/g }
        s/\b[0-9A-Fa-f]{40}\b/<id>/g;
        s/\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f-]{8,}\b/<id>/g;
        s/\b(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{10}\b/<team>/g;
      '
  }

  say() { printf '%s\n' "$*" | redact; }

  step_start() {
    STEP=$1
    STEP_T0=$SECONDS
    STARTED=1
    echo "==> $1"
  }

  record() { # step status detail
    REPORT="$REPORT$(printf '  %-8s %-5s %4ss  %s' "$1" "$2" "$((SECONDS - STEP_T0))" "${3:-}")"$'\n'
  }

  step_ok() { record "$STEP" ok "${1:-}"; }

  die() { # exit-code reason [hint lines...]
    local code=$1 reason=$2
    shift 2
    REASON=$reason
    record "$STEP" FAIL "$reason"
    say "$reason"
    local line
    for line in "$@"; do say "  $line"; done
    exit "$code"
  }

  # shellcheck disable=SC2329  # runs from the EXIT trap
  finish() {
    local rc=$?
    [ "$STARTED" = 1 ] || exit "$rc"
    echo
    echo "---- report (safe to paste: no identity, team, account or host names) ----"
    echo "commit: $COMMIT"
    if [ "$CHECK" = 1 ]; then echo "mode:   --check (ad-hoc build, nothing installed)"; fi
    printf '%s' "$REPORT" | redact
    if [ "$rc" != 0 ]; then
      say "RESULT: failed at step '$STEP' (exit $rc): ${REASON:-unexpected error}"
    elif [ "$CHECK" = 1 ]; then
      echo "RESULT: ok: $COMMIT builds (ad-hoc signature, nothing installed)"
    elif [ "$ADHOC" = 1 ]; then
      echo "RESULT: ok: installed $COMMIT and relaunched; AD-HOC signature, so permissions must be granted again"
    else
      echo "RESULT: ok: installed $COMMIT and relaunched"
    fi
    exit "$rc"
  }
  trap finish EXIT

  # Keep the lines of a log that look like errors, redacted.
  show_errors() { # logfile
    local n
    n=$(grep -c -E 'error:|fatal:' "$1" 2>/dev/null || true)
    if [ "${n:-0}" -gt 0 ]; then
      echo "  first errors (of $n):"
      grep -E 'error:|fatal:' "$1" | head -8 | redact | sed 's/^/    /'
    else
      echo "  (no 'error:' line in the log; the end of it:)"
      tail -n 6 "$1" | redact | sed 's/^/    /'
    fi
    echo "  full log (on the Mac, not filtered): $(printf '%s' "$1" | redact)"
  }

  # ---- source ------------------------------------------------------------------

  step_start source
  COMMIT=$(git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)

  if [ "$PULL" = 1 ]; then
    if [ -n "$(git status --porcelain)" ]; then
      die "$EX_SOURCE" "the working tree has uncommitted changes" \
        "Building would mix them into the install, and fetching could clash with them." \
        "Commit or stash them, or pass --no-pull to build the tree as it is."
    fi
    if [ -n "$REF" ]; then
      git fetch --quiet --tags --prune origin 2>/dev/null ||
        die "$EX_SOURCE" "git fetch failed" "Check the network and that origin is reachable."
      if git rev-parse --verify --quiet "refs/remotes/origin/$REF^{commit}" >/dev/null; then
        target="origin/$REF"
      elif git rev-parse --verify --quiet "$REF^{commit}" >/dev/null; then
        target=$REF
      else
        die "$EX_SOURCE" "ref not found after fetching: $REF" \
          "Push the branch first, or give a tag or a commit that is on origin."
      fi
      git checkout --quiet --detach "$target" ||
        die "$EX_SOURCE" "could not check out $REF"
    else
      branch=$(git symbolic-ref --quiet --short HEAD) ||
        die "$EX_SOURCE" "HEAD is detached, so there is no branch to fast-forward" \
          "Use --ref <branch or tag> to pick what to build, or --no-pull."
      git rev-parse --verify --quiet '@{upstream}' >/dev/null ||
        die "$EX_SOURCE" "branch $branch has no upstream" \
          "Use --ref <branch> or --no-pull."
      git fetch --quiet origin 2>/dev/null ||
        die "$EX_SOURCE" "git fetch failed" "Check the network and that origin is reachable."
      git merge --quiet --ff-only '@{upstream}' >/dev/null 2>&1 ||
        die "$EX_SOURCE" "cannot fast-forward $branch to its upstream" \
          "This clone has commits the remote does not, or history was rewritten." \
          "Do not build from it: use --ref <branch>, or fix the clone."
    fi
    COMMIT=$(git rev-parse --short=12 HEAD)
    step_ok "$COMMIT"
  else
    if [ -n "$(git status --porcelain)" ]; then COMMIT="$COMMIT (with uncommitted changes)"; fi
    echo "building the tree as it is"
    step_ok "--no-pull"
  fi

  # ---- setup: toolchain and signing identity -------------------------------------

  step_start setup
  [ "$(uname)" = Darwin ] ||
    die "$EX_SETUP" "this script builds a macOS app: run it on the Mac"
  command -v swift >/dev/null 2>&1 ||
    die "$EX_SETUP" "swift is not available" "Install Xcode (or its command line tools) and open it once."
  command -v codesign >/dev/null 2>&1 ||
    die "$EX_SETUP" "codesign is not available" "Install Xcode (or its command line tools)."
  [ -f scripts/package-app.sh ] ||
    die "$EX_SETUP" "scripts/package-app.sh is not in this commit"

  # What to sign with: $CODESIGN_IDENTITY, then scripts/codesign-identity.local
  # (the order scripts/package-app.sh uses), then the Mac's only "Apple
  # Development" identity. Never ad-hoc unless one of the first two says "-".
  # codesign gets the certificate's hash, so the name is in no command line.
  IDENTITY=""
  if [ "$CHECK" = 1 ]; then
    IDENTITY=-
    step_ok "ad-hoc (--check)"
  else
    want=${CODESIGN_IDENTITY:-}
    if [ -z "$want" ] && [ -f "$IDENTITY_FILE" ]; then
      want=$(head -n 1 "$IDENTITY_FILE" | tr -d '\r\n')
    fi
    if [ "$want" = "-" ]; then
      IDENTITY=-
      ADHOC=1
      echo "WARNING: ad-hoc signature was asked for. macOS ties the microphone and"
      echo "Accessibility permissions to the signature, so they must be granted again"
      echo "after every install."
      step_ok "ad-hoc (asked for)"
    else
      # One "<hash> <name>" line per valid identity; the same certificate can
      # be listed once per keychain.
      idlist=$({ security find-identity -v -p codesigning 2>/dev/null || true; } |
        sed -n 's/^ *[0-9][0-9]*) \([0-9A-F]\{40\}\) "\(.*\)"$/\1 \2/p' | sort -u)
      while IFS= read -r idline; do
        [ -n "$idline" ] || continue
        idname=${idline#* }
        add_secret "${idline%% *}"
        add_secret "$idname"
        idperson=${idname#*: }
        add_secret "${idperson% (*}"
      done <<EOF
$idlist
EOF
      [ -z "$want" ] || add_secret "$want"
      matches=$(printf '%s\n' "$idlist" | OD_WANT="$want" awk '
        {
          hash = $1
          name = substr($0, 42)
          want = ENVIRON["OD_WANT"]
          if (want == "") {
            if (index(name, "Apple Development: ") == 1) print hash
          } else if (hash == want || name == want) {
            print hash
          }
        }' | sort -u)
      count=$(printf '%s' "$matches" | grep -c . || true)
      if [ "$count" = 0 ] && [ -n "$want" ]; then
        die "$EX_SETUP" "the configured signing identity is not in the keychain" \
          "It comes from CODESIGN_IDENTITY or $IDENTITY_FILE and must be the exact name" \
          "(or the hash) that this lists: security find-identity -v -p codesigning"
      elif [ "$count" = 0 ]; then
        die "$EX_SETUP" "no Apple Development signing identity on this Mac" \
          "Sign in with an Apple ID in Xcode > Settings > Accounts and let it create an" \
          "Apple Development certificate. To use another identity, put its name on one" \
          "line in $IDENTITY_FILE (not in git). See docs/MAC-INSTALL.md."
      elif [ "$count" != 1 ]; then
        die "$EX_SETUP" "$count signing identities match, so the choice is not clear" \
          "Put the name of the one to use on one line in $IDENTITY_FILE (not in git)." \
          "List them with: security find-identity -v -p codesigning"
      fi
      IDENTITY=$matches
      if [ -n "$want" ]; then step_ok "configured identity"; else step_ok "the Apple Development identity"; fi
    fi
  fi

  # ---- build and sign ------------------------------------------------------------

  step_start build
  mkdir -p "$LOG_DIR"
  LOG="$LOG_DIR/build.log"
  echo "release build (log: $(printf '%s' "$LOG" | redact))"
  if [ "$IDENTITY" != "-" ] && [ -n "${SSH_CONNECTION:-}${SSH_TTY:-}" ]; then
    echo "  note: this looks like a remote shell. Signing usually fails there (the"
    echo "  login keychain is not available): use scripts/mac-install-helper.sh run."
  fi
  set +e
  CODESIGN_IDENTITY="$IDENTITY" /bin/sh scripts/package-app.sh release >"$LOG" 2>&1
  build_rc=$?
  set -e
  if grep -q -E 'errSecInternalComponent|User interaction is not allowed' "$LOG"; then
    die "$EX_SIGNING" "signing cannot use the login keychain from here" \
      "This happens in a remote shell (ssh) or with a locked keychain: codesign" \
      "reports errSecInternalComponent. Start the install through" \
      "scripts/mac-install-helper.sh run, or in a Terminal window on the Mac, with" \
      "the Mac unlocked. If a keychain prompt appears on the Mac the first time," \
      "answer it with \"Always Allow\"."
  fi
  if [ "$build_rc" != 0 ]; then
    show_errors "$LOG"
    if grep -q '^==> codesign:' "$LOG"; then
      die "$EX_SIGNING" "the build succeeded but signing failed"
    fi
    die "$EX_BUILD" "the build failed"
  fi
  [ -d "$BUILT" ] || die "$EX_BUILD" "the build succeeded but the app was not where expected"
  codesign --verify --deep --strict "$BUILT" >/dev/null 2>&1 ||
    die "$EX_SIGNING" "the built app does not pass signature verification"
  if [ "$IDENTITY" != "-" ] && codesign -dv "$BUILT" 2>&1 | grep -q 'Signature=adhoc'; then
    die "$EX_SIGNING" "the built app has an ad-hoc signature, not the identity asked for"
  fi
  if [ "$IDENTITY" = "-" ]; then step_ok "signed ad-hoc"; else step_ok "signed with the identity"; fi

  if [ "$CHECK" = 1 ]; then
    exit "$EX_OK"
  fi

  # ---- install -------------------------------------------------------------------

  step_start install
  STAGE="$DEST_DIR/.$APP_NAME.app.new"
  OLD="$DEST_DIR/.$APP_NAME.app.old"
  me=$(id -u)

  running_pids() { pgrep -u "$me" -x "$EXECUTABLE" 2>/dev/null || true; }

  # Ask the app to end (SIGTERM), wait up to 10 s, then force it. Every copy
  # of the app this user runs is stopped: two would fight over the shortcut.
  stop_app() {
    local pids n=0
    pids=$(running_pids)
    [ -n "$pids" ] || return 0
    WAS_RUNNING=1
    # shellcheck disable=SC2086  # one argument per pid
    kill $pids 2>/dev/null || true
    while [ -n "$(running_pids)" ]; do
      n=$((n + 1))
      if [ "$n" = 20 ]; then
        pids=$(running_pids)
        # shellcheck disable=SC2086
        kill -9 $pids 2>/dev/null || true
      fi
      [ "$n" -lt 30 ] || return 1
      sleep 0.5
    done
  }

  mkdir -p "$DEST_DIR" || die "$EX_INSTALL" "cannot create the Applications folder"
  rm -rf "$STAGE" "$OLD"
  ditto "$BUILT" "$STAGE" 2>"$LOG_DIR/install.log" ||
    die "$EX_INSTALL" "could not copy the app into the Applications folder"
  codesign --verify --deep --strict "$STAGE" >/dev/null 2>&1 || {
    rm -rf "$STAGE"
    die "$EX_INSTALL" "the copied app does not pass signature verification"
  }
  stop_app || {
    rm -rf "$STAGE"
    die "$EX_INSTALL" "the running app would not stop" "Quit Open Dictation on the Mac, then try again."
  }
  if [ -e "$DEST" ]; then
    mv "$DEST" "$OLD" || {
      rm -rf "$STAGE"
      die "$EX_INSTALL" "could not move the installed app aside"
    }
  fi
  if ! mv "$STAGE" "$DEST"; then
    if [ -e "$OLD" ]; then mv "$OLD" "$DEST" || true; fi
    die "$EX_INSTALL" "could not put the new app in place"
  fi
  rm -rf "$OLD"
  if [ "$WAS_RUNNING" = 1 ]; then step_ok "replaced; the running app was stopped"; else step_ok "the app was not running"; fi

  # ---- launch --------------------------------------------------------------------

  step_start open
  if ! open "$DEST" >"$LOG_DIR/launch.log" 2>&1; then
    show_errors "$LOG_DIR/launch.log"
    die "$EX_LAUNCH" "installed, but the app could not be opened" \
      "Opening needs the logged-in desktop session: use scripts/mac-install-helper.sh" \
      "run, or open the app on the Mac."
  fi
  n=0
  while [ -z "$(running_pids)" ]; do
    n=$((n + 1))
    [ "$n" -lt 30 ] || die "$EX_LAUNCH" "installed, but the app did not start within 15 s"
    sleep 0.5
  done
  sleep 2
  [ -n "$(running_pids)" ] ||
    die "$EX_LAUNCH" "installed, but the app quit right after starting" \
      "Look for a crash report in Console on the Mac."
  step_ok
  exit "$EX_OK"
}

main "$@"   # always exits
