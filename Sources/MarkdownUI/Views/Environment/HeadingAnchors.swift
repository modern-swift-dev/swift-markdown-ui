import SwiftUI

/// Scrolls to the headings of a document.
///
/// SwiftUI ignores a request to scroll to a view that doesn't exist, and a lazy stack only creates the rows near
/// the visible area. It does find the identifiers of its own rows, but not of the views inside them.
@MainActor final class HeadingAnchors {
    /// A visible view that SwiftUI can find headings by.
    enum Source: Equatable {
        case heading(String)
        /// The headings among the rows of a lazy stack, most of which don't exist.
        case lazyStack([String])

        func contains(_ identifier: String) -> Bool {
            switch self {
                case let .heading(heading):
                    heading == identifier
                case let .lazyStack(headings):
                    headings.contains(identifier)
            }
        }
    }

    /// A request to scroll to a heading that doesn't exist yet.
    private struct Request {
        let identifier: String
        let proxy: ScrollViewProxy
        let onMiss: () -> Void

        @MainActor func scroll() {
            self.proxy.scrollTo(self.identifier, anchor: .top)
        }
    }

    private var sources: [Namespace.ID: Source] = [:]
    private var pending: Request?

    /// Scrolls to a heading.
    /// - Parameters:
    ///   - row: The row of a lazy stack that creates the heading together with all of its content.
    ///   - onMiss: Called if the heading is out of reach.
    func scroll(to identifier: String, in row: ContainerRowID?, with proxy: ScrollViewProxy, onMiss: @escaping () -> Void) {
        self.pending = nil
        let request = Request(identifier: identifier, proxy: proxy, onMiss: onMiss)
        if self.sources.values.contains(.heading(identifier)) {
            request.scroll()
        } else if self.sources.values.contains(where: { $0.contains(identifier) }) {
            self.pending = request
            request.scroll()
        } else if let row {
            self.pending = request
            proxy.scrollTo(row, anchor: .top)
        } else {
            onMiss()
        }
    }

    fileprivate func add(_ source: Source, of view: Namespace.ID) {
        self.sources[view] = source
        if let pending = self.pending, source.contains(pending.identifier) {
            if case .heading = source {
                self.pending = nil
            }
            pending.scroll()
        }
    }

    fileprivate func update(_ source: Source, of view: Namespace.ID) {
        if self.sources[view] != nil {
            self.sources[view] = source
        }
    }

    fileprivate func remove(_ view: Namespace.ID) {
        let source = self.sources.removeValue(forKey: view)
        // SwiftUI estimates where a row is, and can scroll past a lazy stack that is inside another one.
        if let pending = self.pending, case .lazyStack = source, source?.contains(pending.identifier) == true {
            self.pending = nil
            pending.onMiss()
        }
    }
}

/// Identifies the row of a quote or list among the top-level blocks of a document.
struct ContainerRowID: Hashable {
    let document: ObjectIdentifier
    let index: Int

    @MainActor init(document: HeadingAnchors, index: Int) {
        self.document = ObjectIdentifier(document)
        self.index = index
    }
}

/// Makes headings available to links while the modified view is visible.
struct HeadingAnchorsModifier: ViewModifier {
    @Environment(\.headingAnchors) private var anchors
    @Namespace private var view

    let source: HeadingAnchors.Source

    func body(content: Content) -> some View {
        content
            .onAppear {
                self.anchors?.add(self.source, of: self.view)
            }
            .onDisappear {
                self.anchors?.remove(self.view)
            }
            .onChange(of: self.source) { _, source in
                self.anchors?.update(source, of: self.view)
            }
    }
}

extension EnvironmentValues {
    /// Shared with the Markdown views that block styles nest in a document, whose headings keep their identifiers.
    @Entry var headingAnchors: HeadingAnchors?
}
