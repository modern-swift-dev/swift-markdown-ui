import Observation

/// Keeps the content that one mounted Markdown view shows, and parses new sources for it off the main actor.
@MainActor @Observable final class BackgroundMarkdownParser {
    /// A finished parse is the only change that must update the view.
    private var finishedParseCount = 0
    /// The view records what it shows while it computes its body, so none of this is observed.
    @ObservationIgnored private var shownContent = MarkdownContent()
    /// The source of the shown content, when it was parsed here.
    @ObservationIgnored private var shownSource: ByteExactString?
    @ObservationIgnored private var latestSource: ByteExactString?
    @ObservationIgnored private var running: (source: ByteExactString, task: Task<Void, Never>)?

    var content: MarkdownContent {
        _ = self.finishedParseCount
        return self.shownContent
    }

    /// Records content that the view shows without parsing it here.
    func show(_ content: MarkdownContent) {
        self.cancel()
        self.shownContent = content
        self.shownSource = nil
    }

    func parse(_ source: ByteExactString) {
        self.latestSource = source
        if source == self.shownSource {
            self.cancel()
        } else if let running = self.running {
            // Let the parse of a stream or an edit finish, or a source that changes faster than
            // it parses would never be shown. Any other source has left that document behind.
            if !source.isRevision(of: running.source) {
                running.task.cancel()
                self.start(source)
            }
        } else {
            self.start(source)
        }
    }

    func cancel() {
        self.running?.task.cancel()
        self.running = nil
    }

    private func start(_ source: ByteExactString) {
        self.running = (source, Task {
            // A cancelled parse stops early, and its result must not replace the newer content.
            guard let content = try? await MarkdownContent(cancellableParsing: source.string), !Task.isCancelled else {
                return
            }
            self.finish(source, content)
        })
    }

    private func finish(_ source: ByteExactString, _ content: MarkdownContent) {
        self.shownContent = content
        self.shownSource = source
        self.finishedParseCount += 1
        if let latest = self.latestSource, latest != source {
            self.start(latest)
        } else {
            self.running = nil
        }
    }
}
