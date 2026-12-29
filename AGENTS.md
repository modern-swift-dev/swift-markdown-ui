## Agent skills

### Issue tracker

GitHub Issues in `modern-swift-dev/swift-markdown-ui`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `CONTEXT.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## macOS tests and windows

Dangling windows crash the owner's Mac. On 2026-12-29 our tests left about 11,400 of them behind, the window server stalled, and macOS ended the owner's login session, twice. These rules hold for every macOS test run, including throwaway probes and stress tests, in any worktree or scratch copy:

- **One run at a time on the whole machine.** Wait until `pgrep -fl 'MacOSX.platform.*/xctest|usr/bin/xctest'` shows no other run, and run suites one after the other. Simulator runs may go in parallel.
- **Create windows with `TestWindow`.** `make lint` rejects `NSWindow(` in tests.
- **Loops: reuse one window.** If each pass needs its own, make it in an `autoreleasepool`, set its `contentView` to `nil`, and after the pool call `RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))`. The window server only removes windows while the run loop runs.
- **Prove a loop is flat before you scale it.** Run at most 100 passes while counting the process's windows with `CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID)`. Go higher only when the count stays flat.
- **End what you started.** A stopped or timed-out `swift test` leaves its `xctest` process running, windows included. Find it with the `pgrep` above and end it.
- **Pass this section on** to every agent you delegate test work to.
