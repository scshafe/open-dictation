# Verification

The historical results below describe the original development session.
Private server details have been replaced with placeholders. Interactive
checks remain pending unless explicitly recorded otherwise.

Host for automated checks: macOS 26.6.1 arm64, Swift 6.3.1, CLT-only (no
Xcode — XCTest module unavailable, so the dependency-free runner below is
the executed suite; the XCTest sources are parse-checked and mirror it).

## Publication checks (2026-10-12)

- Dependency-free runner: **161 checks, 0 failures** on the publication host.
- Real HTTP adapter against a temporary loopback mock: **2 checks, 0 failures**.
- Independent SwiftPM consumer: public library compilation, response/error
  parsing, configuration, and synthetic WAV round-trip passed.
- App release packaging and ad-hoc signature verification passed.
- XCTest runs in macOS CI with full Xcode; the local host uses Command Line
  Tools. Interactive microphone, focus, shortcut, and insertion checks below
  remain unverified in this publication pass.

## Historical development checks (2026-09-10)

- `swift build` — clean (warnings only: Sendable/`await` style notes).
- `swift run OpenDictationSelfTest` — **157 checks, 0 failures**: session
  transitions, double-stop, cancel-during-recording/transcription, stale
  response isolation, exactly-once insertion, fallback-only-after-unsupported,
  no-paste-after-uncertain, concurrent-insert refusal, retryable-vs-terminal
  failure, audio cleanup on success/cancel/discard, retention of uncommitted
  transcripts, editor-open invalidation, recorder-failure and invalid-endpoint
  handling, multipart encoding + conditional fields/auth, response parsing +
  status classification, WAV validity, real 44.1k→16k resample, buffer
  conversion exactness, destination refusal cases, clipboard policy, adapter
  success/error/timeout/size-guard via stubbed transport, redirect-guard
  same-origin-follow / cross-origin-refuse, refused-redirect 3xx →
  `redirectBlocked`, origin comparison including the effective port,
  capture-file processing-format pinning with lossless >4096-frame writes for
  mono and stereo, direct-write confirmation signals (echoed selection /
  string-for-range / caret-after-text), microphone prompt granted and denied
  paths, visible duration limit, input-device change, system sleep, and retry
  from a retained session.
- Empirical AVAudioFile probe (this host): the two-argument
  `AVAudioFile(forWriting:settings:)` yields a deinterleaved processing format
  for 2-channel input, and every interleaved write then fails with -50 (mono
  was unaffected). Pinning the format with the four-argument initializer
  writes 33,472 frames losslessly for both channel counts. Fixed in
  `AudioRecorder.makeCaptureFile`; regression-tested in both runners.
- Keychain probe (this host): SecItemAdd / SecItemUpdate / SecItemCopyMatching /
  SecItemDelete with the app's exact query all return errSecSuccess.
- App Transport Security probe (this host): a bundle carrying the project
  Info.plist reaches plain `http://` on loopback; a LAN address was not
  blocked by ATS (no -1022), though the macOS Application Firewall / Local
  Network privacy can still stall LAN traffic until the user allows it.
- `swift run OpenDictationSelfTest --live-mock http://127.0.0.1:18096`
  against `tools/mock_transcription_server.py` — real adapter → real server,
  contract confirmed server-side
  (`file=recording.wav mime=audio/wav riff=True model=live-probe`).
- Mock server curl checks: multipart inspection, missing-file 400, token
  401/200, `--fail 500`, deterministic `MOCK TRANSCRIPT` labeling.
- `./scripts/package-app.sh` (debug) — produces signed `.app`; launch stays
  resident with no crash; quits cleanly on Apple event. (Process-level check;
  windowing not assertable without assistive access in this environment.)

- Real endpoint, unauthenticated (2026-09-10): Open WebUI's embedded STT at
  `https://<host>.<tailnet>.ts.net/api/v1/audio/transcriptions`
  over Tailscale — MagicDNS resolves, Let's Encrypt certificate validates with
  ordinary system TLS, and both `curl` and the app's own adapter
  (`swift run OpenDictationSelfTest --live-endpoint app --clip …`) receive
  `401 {"detail":"Not authenticated"}`, classified as the auth error. App
  preferences were set to that URL with `language=en` and 300 s / 900 s
  timeouts and decode correctly.
- Real endpoint, authenticated (2026-09-10, same server): with an Open WebUI
  API key saved as the bearer token in the app (Keychain), `swift run
  OpenDictationSelfTest --live-endpoint app --clip clip.wav` sent a 4.0 s
  `say`-generated clip ("This is the Open Dictation test clip. One, two,
  three.") and received `"This is the open dictation test clip, 1, 2, 3."`
  in 1.4 s — **authentication and end-to-end recognition confirmed** through
  the app's real adapter. The interactive in-app flows (item 10 below and
  items 1–9) remain to be exercised by hand.

## Overlay and menu bar (2026-12-08): requires an interactive Mac, all UNTESTED

The recording overlay and the menu-bar-only launch were written without a
Mac. CI compiles them and runs the state rules (`OverlayPresentation`) in
both test runners; nothing below was seen on a screen.

A. **Launch**: after an install, no window opens and no Dock icon appears;
   the menu bar shows the microphone icon. The app is not in the Cmd-Tab
   switcher.
B. **Menu**: the menu bar menu opens the window on the Dictate tab ("Review
   Transcripts…"), on Settings and on Permissions; the window comes to the
   front and takes the keyboard. Cmd-C, Cmd-V, Cmd-W and Cmd-Q work in it.
   Opening the app again from Finder shows the window.
C. **Look**: the shortcut shows a dark translucent rounded pill at the bottom
   centre, above the Dock, with a soft shadow, no title bar and no close
   button; it cannot be dragged. Text is readable on a light and on a dark
   desktop.
D. **Content while recording**: pulsing red dot, level bar that follows the
   voice, elapsed time, and the "esc cancel" hint.
E. **Focus**: with the caret in TextEdit, the caret keeps blinking and typing
   still lands in TextEdit while the pill is shown, in every state, and after
   clicking a button on it.
F. **Esc**: cancels a recording ("Canceled" shows briefly). Before a
   recording and from the moment it ends (transcribing included), Esc reaches
   the app in front again, for example it closes a sheet.
G. **States**: transcribing (spinner, its cancel button works), then
   "Inserted" for about a second; with an unreachable endpoint, the failure
   with Retry and Review for about ten seconds.
H. **Kept for review**: change the focus during transcription; the pill says
   the transcript was kept and offers Insert and Review. Insert works after
   clicking back into the original field; Review opens the window.
I. **Screens and Spaces**: the pill appears on the screen with the window
   being typed in (two displays), over a full-screen app, and stays when
   switching Spaces.
J. **Clicks**: while recording, a click on the pill goes to the window under
   it.
K. **Accessibility**: with Reduce Motion on, the pill appears and disappears
   without a fade and the dot does not pulse. With VoiceOver on, each state
   is announced.
L. **Notices**: with an invalid endpoint URL, the shortcut shows the message
   on the pill with an Open button.

## Requires an interactive Mac (procedures; all UNTESTED, not assumed)

1. **Main-window record→transcribe→copy**: launch `.app`, open the window
   from the menu bar, grant mic, point at
   mock, Record 3 s, Stop → `MOCK TRANSCRIPT` appears; Copy works.
2. **Shortcut start/stop in TextEdit**: put caret in TextEdit, press
   ⌥⇧Space → the overlay appears, TextEdit stays frontmost (caret still blinks;
   typing still lands in TextEdit); press again → transcribing → result.
3. **No focus theft**: overlay show AND elapsed/level updates never activate
   the app; its buttons are clickable without focus change. (Controller logs + records
   a focus check per presentation; confirm frontmost bundle unchanged.)
4. **Auto-insert once**: unchanged TextEdit selection → text inserted exactly
   once at caret; selected text replaced as typing would.
5. **Stale refusal**: during recording/transcription, switch app / window /
   move caret / change selection → no insertion; transcript kept with reason.
6. **Fallbacks**: field without AX support → single paste, clipboard restored;
   missing Accessibility → kept + Copy guidance; secure field → refused.
7. **Errors**: kill mock mid-request → classified error, audio kept, explicit
   Retry succeeds after restart; Cancel mid-transcription → no late insert.
8. **Devices**: unplug/change input mid-recording → loud stop, no hang.
9. **Compat table**: Safari textarea; one Electron app (e.g. VS Code/Slack);
   Spaces switching; full-screen Space; record verdicts per app/operation.
10. **Real endpoint, in-app**: CLI recognition is confirmed (see Performed).
    Still untested by hand: the Settings "Send 0.5 s test tone" button against
    this server (expect the "empty transcript … transport and authentication
    work" success line) and a spoken dictation from the Dictate tab and from
    TextEdit via the shortcut.

Record results (pass/fail + build date) in a copy of this file or the repo
issue tracker; do not mark items passed by assumption.
