import SwiftUI

struct ThematicBreakView: View {
    @Environment(\.theme.thematicBreak) private var thematicBreak

    var body: some View {
        // A divider is only horizontal inside a vertical stack, which a list item with a single block doesn't have.
        VStack(spacing: 0) {
            self.thematicBreak.makeBody(configuration: ())
        }
    }
}
