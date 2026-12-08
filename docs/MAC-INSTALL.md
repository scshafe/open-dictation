# Install on a Mac from another machine

Two scripts put a signed release build of the app in
`~/Applications/Open Dictation.app` on a Mac and relaunch it:

- `scripts/mac-install.sh` does the work: fetch, build, sign, install,
  relaunch. It must run in the Mac's logged-in desktop session.
- `scripts/mac-install-helper.sh` starts it from a remote shell (ssh), through
  one LaunchAgent in the desktop session.

They are modelled on animation-viewer's `phone-install.sh` and
`phone-install-helper.sh`. What was measured there: a signed build started
over ssh fails with `errSecInternalComponent`, because a remote shell cannot
use the login keychain. The same build started from a LaunchAgent in the
desktop session (`launchctl bootstrap gui/<uid>`, then `kickstart`) signs with
no prompt.

> Status: the scripts were written without access to a Mac that has a signing
> identity. CI runs the whole path on a macOS runner with an ad-hoc signature.
> [What still needs a check on the real Mac](#needs-the-owners-check-on-the-real-mac)
> is listed at the end.

## Why a stable signature

macOS ties the microphone and Accessibility permissions to the app's code
signature. An ad-hoc signature changes with every build, so every rebuild
loses both permissions. A build signed with the same Apple Development
identity keeps them. The installer therefore never falls back to ad-hoc.

## What the Mac needs

- Xcode (or its command line tools) for `swift` and `codesign`. XcodeGen is
  not used: the app is a SwiftPM package and `scripts/package-app.sh` makes
  the bundle.
- One Apple Development signing identity in the login keychain (Xcode >
  Settings > Accounts creates it).
- A clone of this repository, for example in `~/Projects/open-dictation`.
- A user logged in at the Mac, with the Mac awake.

## Once per Mac

In a remote shell or a Terminal window on the Mac, from the checkout:

```sh
scripts/mac-install-helper.sh install
```

This writes `~/Library/LaunchAgents/com.scshafe.opendictation.mac-install.plist`
and loads it. The job runs only when asked. macOS may show it as a new
background item in System Settings > General > Login Items.

## Every install

From the other machine, with `<mac>` standing for however you reach the Mac:

```sh
ssh <mac> 'cd ~/Projects/open-dictation && scripts/mac-install-helper.sh run --ref main'
```

- `run` with no `--ref` fast-forwards the checkout's current branch and builds
  it.
- `run --ref <ref>` builds a pushed branch, a tag or a commit. The checkout is
  put back on its branch afterwards.
- `run --no-wait` returns at once; `status` shows the result later.
- `status` shows whether the helper is installed and loaded, whether a run is
  going, the last result, and whether the app is installed and running.
- `uninstall` removes the LaunchAgent and its state folder. The app stays.

`run` prints the installer's output as it happens and exits with its exit
code. The working tree must be clean: the installer refuses to build a tree
with uncommitted changes.

A request carries one value, the git ref. It is checked when `run` reads it
and again in the job (letters, digits, `.`, `_`, `/`, `-`; at most 100
characters).

## What the installer does

1. **source**: fetches and checks out what to build.
2. **setup**: checks the tools and picks the signing identity (below).
3. **build**: runs `scripts/package-app.sh release` with that identity, then
   verifies the signature and that it is not ad-hoc.
4. **install**: copies the app next to its destination, verifies the copy,
   stops the running app, and swaps the new app in.
5. **open**: opens the app and checks that it is still running two seconds
   later.

Stopping the app ends a dictation in progress: its recording and any
transcript not yet inserted are lost. Every copy of the app that the user
runs is stopped, wherever it was started from.

### Which identity signs

In this order:

1. `CODESIGN_IDENTITY` in the environment (a direct run only; the LaunchAgent
   does not pass it on).
2. The first line of `scripts/codesign-identity.local`. This file is not in
   git.
3. The Mac's only `Apple Development` identity.

The value is an identity's name or its hash, as
`security find-identity -v -p codesigning` lists them. With several Apple
Development identities and no configured choice, the installer stops (exit
4) instead of guessing. The value `-` asks for an ad-hoc signature; the
report then says in capitals that permissions must be granted again. CI uses
this.

Keep the same identity from one install to the next. A different identity is
a different signature, and both permissions must be granted again once.

### Running it directly

In a Terminal window on the Mac:

```sh
scripts/mac-install.sh                # fast-forward the current branch
scripts/mac-install.sh --ref <ref>    # a pushed branch, tag or commit
scripts/mac-install.sh --no-pull      # the tree as it is, even if dirty
scripts/mac-install.sh --check        # ad-hoc build only; nothing installed
```

`--check` needs no identity and no desktop session, so it also works over
ssh. It answers "does this commit build on this Mac".

## Exit codes

`scripts/mac-install.sh`, and `scripts/mac-install-helper.sh run` when the
install ran:

| Code | Meaning |
|---|---|
| 0 | Installed and relaunched (with `--check`: the build succeeded). |
| 2 | Wrong arguments. |
| 3 | Source: uncommitted changes, or git could not fetch, fast-forward or check out the ref. |
| 4 | Setup: not a Mac, no Swift toolchain, or no single usable signing identity. |
| 5 | The build failed. |
| 6 | Signing failed, the login keychain is out of reach, or the result is ad-hoc when an identity was asked for. |
| 9 | Install: the running app would not stop, or the copy failed. The earlier app stays in place. |
| 10 | Installed, but the app did not start or quit right after starting. |

Codes 7 and 8 are unused, so the numbers match the phone installer.

`scripts/mac-install-helper.sh` adds:

| Code | Meaning |
|---|---|
| 2 | Wrong arguments, a refused `--ref`, or `install` could not write its files. |
| 11 | The helper is not installed or not loaded: run `install`. |
| 12 | A run is already going. |
| 13 | The desktop session is out of reach: nobody is logged in, or the Mac is asleep. |
| 14 | The job ended without a result, or `run` stopped watching after 60 minutes. |
| 130 | `run` was interrupted; the job keeps going. |

## What is printed and what is kept

Everything the installer prints passes a filter that removes the home path,
the account and host names, the signing identity's name and hash, and
anything shaped like a team id. The report at the end is meant to be pasted
into an issue. The full build log is not filtered and stays on the Mac:

- `~/Library/Caches/open-dictation-install/`: `build.log`, `install.log`,
  `launch.log` of the last run.
- `~/Library/Application Support/open-dictation-mac-install/`: the helper's
  request, the streamed log and the last result. `uninstall` removes it.

No audio, transcript or token is read or written by either script.

## First launch after the first signed install

These are done once at the Mac, by hand:

1. Start a recording: macOS asks for the microphone. Allow it.
2. Open the app's Permissions tab and grant Accessibility in System
   Settings > Privacy & Security.

After that, an install signed with the same identity keeps both.

## Needs the owner's check on the real Mac

CI covers `install`, `run --ref`, `status`, a second `run` that replaces the
running app, and `uninstall`, on a macOS runner with an ad-hoc signature. It
cannot cover a real identity or the permissions. Not yet verified:

1. `install` over ssh loads the LaunchAgent (`status` shows `loaded: yes`).
2. `run --ref main` over ssh ends with `RESULT: ok` and exit 0, and no
   keychain prompt waits on the Mac's screen. If a prompt appears, the run
   waits for it: answer "Always Allow" once.
3. The setup step picks the identity by itself (`the Apple Development
   identity` in the report). If it reports several, write the name of one in
   `scripts/codesign-identity.local`.
4. The report contains no name, team id, host name or home path.
5. The app is open after the run, and was replaced when it was already
   running.
6. After a second `run`, the microphone and Accessibility permissions still
   hold without being granted again. This is the point of the signed build.
7. `scripts/mac-install.sh` run directly over ssh fails with exit 6, as
   measured for the phone installer.
