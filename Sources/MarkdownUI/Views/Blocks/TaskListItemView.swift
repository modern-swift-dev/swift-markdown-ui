internal import MarkdownUICore
import SwiftUI

struct TaskListItemView: View {
    @Environment(\.theme.listItem) private var listItem

    private let item: RawTaskListItem

    init(item: RawTaskListItem) {
        self.item = item
    }

    var body: some View {
        self.listItem.makeBody(
            configuration: .init(
                label: .init(TaskListItemLabel(item: self.item)),
                content: .init(configurationBlocks: item.children)
            )
        )
    }

}

struct TaskListItemLabel: View {
    @Environment(\.theme.taskListMarker) private var taskListMarker
    @Environment(\.markdownBlockRenderingMode) private var blockRenderingMode

    let item: RawTaskListItem

    var body: some View {
        Label {
            ListItemBlocks(self.item.children, renderingMode: self.blockRenderingMode.nestedRenderingMode)
        } icon: {
            self.taskListMarker.makeBody(configuration: .init(isCompleted: self.item.isCompleted))
                .markerTextStyle()
                .accessibilityLabel(localized(self.item.isCompleted ? "Completed task" : "Incomplete task"))
        }
        .accessibilityValue(localized(self.item.isCompleted ? "Completed" : "Incomplete"))
    }
}
