#if os(iOS)
    import MarkdownUI
    import SnapshotTesting
    import SwiftUI
    import Testing

    extension SnapshotTests {
        @MainActor
        @Suite(.enabled(if: SnapshotTestSupport.supportsPhoneSnapshots, "Skipping on iPad")) struct MarkdownTests {
            private let layout = SwiftUISnapshotLayout.device(config: .iPhone8)

            @Test func blockquote() {
                let view = MarkdownView {
                    #"""
                    If you'd like to quote someone, use the > character before the line.
                    Blockquotes can be nested, and can also contain other formatting.

                    > “Well, art is art, isn't it? Still,
                    > on the other hand, water is water!
                    > And east is east and west is west and
                    > if you take cranberries and stew them
                    > like applesauce they taste much more
                    > like prunes than rhubarb does. Now,
                    > uh... now you tell me what you
                    > know.”
                    > > “I sent the club a wire stating,
                    > > **PLEASE ACCEPT MY RESIGNATION. I DON'T
                    > > WANT TO BELONG TO ANY CLUB THAT WILL ACCEPT ME AS A MEMBER**.”
                    > > > “Outside of a dog, a book is man's best friend. Inside of a
                    > > > dog it's too dark to read.”

                    ― Groucho Marx
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `code block`() {
                let view = MarkdownView {
                    #"""
                    Use a group to collect multiple views into a single instance,
                    without affecting the layout of those views. After creating a
                    group, any modifier you apply to the group affects all of that
                    group’s members.

                    ```swift
                    Group {
                        Text("SwiftUI")
                        Text("Combine")
                        Text("Swift System")
                    }
                    .font(.headline)
                    ```

                    ― From Apple Developer Documentation
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `verbatim HTML`() {
                let view = MarkdownView {
                    #"""
                    A `Markdown` view ignores HTML blocks and renders
                    them as verbatim text.

                    <p>
                    You can use Markdown syntax instead.
                    </p>

                    The same happens with <strong>HTML inlines</strong>.
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `open code block`() {
                let view = MarkdownView {
                    #"""
                    An empty code block without a closing fence:

                    ```swift
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func paragraphs() {
                let view = MarkdownView {
                    #"""
                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.

                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `centered paragraphs`() {
                let view = MarkdownView {
                    #"""
                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.

                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.
                    """#
                }
                .border(Color.accentColor)
                .padding()
                .multilineTextAlignment(.center)

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `trailing paragraphs`() {
                let view = MarkdownView {
                    #"""
                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.

                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.
                    """#
                }
                .border(Color.accentColor)
                .padding()
                .multilineTextAlignment(.trailing)

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func spacing() {
                let view = MarkdownView {
                    #"""
                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.

                    The sky above the port was the color of television, tuned to a dead channel.

                    It was a bright cold day in April, and the clocks were striking thirteen.
                    """#
                }
                .border(Color.accentColor)
                .padding()
                .markdownBlockStyle(\.paragraph) { configuration in
                    configuration.label
                        .markdownMargin(bottom: .zero)
                }

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func headings() {
                let view = MarkdownView {
                    #"""
                    # Heading 1
                    The sky above the port was the color of television, tuned to a dead channel.
                    ## Heading 2
                    The sky above the port was the color of television, tuned to a dead channel.
                    ### Heading 3
                    The sky above the port was the color of television, tuned to a dead channel.
                    #### Heading 4
                    The sky above the port was the color of television, tuned to a dead channel.
                    ##### Heading 5
                    The sky above the port was the color of television, tuned to a dead channel.
                    ###### Heading 6
                    The sky above the port was the color of television, tuned to a dead channel.
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `thematic break`() {
                let view = MarkdownView {
                    #"""
                    # SwiftUI

                    Declare the user interface and behavior for your app
                    on every platform.

                    ---

                    ## Overview

                    SwiftUI provides views, controls, and layout structures
                    for declaring your app’s user interface.

                    ---

                    ― From Apple Developer Documentation
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func inlines() {
                let view = MarkdownView {
                    #"""
                    **This is bold text**

                    *This text is italicized*

                    ~~This was mistaken text~~

                    **This text is _extremely_ important**

                    ***All this text is important***

                    MarkdownUI is fully compliant with the [CommonMark Spec](https://spec.commonmark.org/current/).

                    Visit https://github.com.

                    Use `git status` to list all new or modified files that haven't yet been committed.

                    You can insert a line break<br>
                    using the HTML `<br>`
                    <br>      tag.
                    """#
                }
                .border(Color.accentColor)
                .padding()

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `inlines styling`() {
                let view = MarkdownView {
                    #"""
                    **This is bold text**

                    *This text is italicized*

                    ~~This was mistaken text~~

                    **This text is _extremely_ important**

                    **_All this text is important_**

                    MarkdownUI is fully compliant with the [CommonMark Spec](https://spec.commonmark.org/current/).

                    Visit https://github.com.

                    Use `git status` to list all new or modified files that haven't yet been committed.
                    """#
                }
                .border(Color.accentColor)
                .padding()
                .markdownTextStyle(\.code) {
                    FontFamilyVariant(.monospaced)
                    BackgroundColor(.yellow)
                }
                .markdownTextStyle(\.strong) {
                    FontWeight(.heavy)
                }
                .markdownTextStyle(\.emphasis) {
                    FontStyle(.italic)
                    UnderlineStyle(.single)
                }
                .markdownTextStyle(\.strikethrough) {
                    ForegroundColor(.primary)
                    BackgroundColor(.primary)
                }
                .markdownTextStyle(\.link) {
                    UnderlineStyle(.init(pattern: .dot))
                }

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `soft break mode space`() {
                let view = MarkdownView {
                    #"""
                    # This is a heading

                    Item 1
                    Item 2
                    Item 3
                    Item 4

                    I would **very much** like to write
                    A long paragraph that spans _multiple lines_
                    But should ~~render differently~~ based on
                    soft break mode
                    """#
                }
                .markdownSoftBreakMode(.space)

                assertSnapshot(of: view, as: .image(layout: layout))
            }

            @Test func `soft break mode line break`() {
                let view = MarkdownView {
                    #"""
                    # This is a heading

                    Item 1
                    Item 2
                    Item 3
                    Item 4

                    I would **very much** like to write
                    A long paragraph that spans _multiple lines_
                    But should ~~render differently~~ based on
                    soft break mode
                    """#
                }
                .markdownSoftBreakMode(.lineBreak)

                assertSnapshot(of: view, as: .image(layout: layout))
            }
        }
    }
#endif
