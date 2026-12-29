## Agent skills

### Issue tracker

GitHub Issues in `modern-swift-dev/swift-markdown-ui`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `CONTEXT.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## macOS tests and windows

Dangling windows crash the owner's Mac. On 2026-12-29 our tests left about 11,400 of them behind, the window server stalled, and macOS ended the owner's login session, twice. These rules hold for every macOS test run, including throwaway probes and stress tests, in any worktree or scratch copy:

- **Run macOS tests with `make test-macos` or `Scripts/test-macos.sh`.** The script takes `swift test` options such as `--filter`. It waits until no other run is active on this Mac, and ends a run that holds more than 600 windows, takes over 10 minutes or outlives the script. A plain `swift test`, `xcodebuild test` or `xctest` has none of this. When the script stops a run, fix the test and keep the limits.
- **Create windows with `TestWindow`.** `make lint` rejects `NSWindow(` in tests.
- **Loops: reuse one window.** If each pass needs its own, make it in an `autoreleasepool`, set its `contentView` to `nil`, and after the pool call `RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))`. The window server only removes windows while the run loop runs.
- **Pass this section on** to every agent you delegate test work to.
