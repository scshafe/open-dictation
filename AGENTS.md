# Open Dictation

Native macOS app and reusable `OpenDictationCore` SwiftPM product. Read
`docs/ARCHITECTURE.md` for ownership and `docs/LIBRARY.md` for consumption.

- Keep shared dictation capabilities in Core; the app supplies platform UI
  and destination/insertion adapters. Extend existing interfaces before
  adding another implementation of the same capability.
- Do not log audio, transcript bodies, tokens, signing identities, or private
  endpoint details. Keep credentials in Keychain and local configuration out
  of Git. Never inspect user recordings for automated verification.
- Run `swift run OpenDictationSelfTest` and
  `python3 scripts/verify-library-consumer.py` after relevant code changes.
  With full Xcode, also run `swift test`.
- Package with `CODESIGN_IDENTITY=- ./scripts/package-app.sh release` for
  reproducible ad-hoc verification without accessing a personal signing key.
- Use synthetic audio and the local mock server for network tests. Real
  microphone, focus, Accessibility insertion, and live endpoint checks require
  separate interactive verification; do not mark them passed by inference.

<!-- scshafe-dev:begin landing -->
## Verify and landing

Managed by scshafe-dev: `dev adopt` and `dev update` refresh this section from `dev.toml`; change `dev.toml`, not these lines.

Before finishing, both of these must pass:

```sh
./scripts/verify
dev check .
```

How a change lands:

1. Work on a branch and open a PR.
2. Run the two commands above. If the repository is private, GitHub Actions does not run for it: verify locally and say in the PR what you ran. If it is public, wait for CI to be green.
3. Merge your own PR with a merge commit, one change at a time: `gh pr merge <N> --merge --subject "Merge #<N>: <title>"`. Never squash or rebase (both are off on the repository), and pass `--subject`: `gh pr merge` does not make the `Merge #N: <title>` subject by itself.

The project's agent may merge its own PR and push `main`; there is no approval gate.
<!-- scshafe-dev:end landing -->
