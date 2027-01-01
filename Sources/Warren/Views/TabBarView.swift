import SwiftUI
import UniformTypeIdentifiers

struct TabBarView: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var draggedTabID: UUID?

    var body: some View {
        HStack(spacing: 1) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 1) {
                    ForEach(store.tabs) { tab in
                        TabButton(tab: tab, isSelected: tab.id == store.selectedTabID)
                            .onDrag {
                                draggedTabID = tab.id
                                return NSItemProvider(object: tab.id.uuidString as NSString)
                            } preview: {
                                TabDragPreview(tab: tab)
                            }
                            .onDrop(
                                of: [.text],
                                delegate: TabReorderDelegate(
                                    tabID: tab.id, draggedTabID: $draggedTabID, store: store)
                            )
                    }
                }
            }
            Button(action: { store.newTab() }) {
                Image(systemName: "plus")
                    .frame(width: 28, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Tab (⌘T)")
            .padding(.trailing, 4)
        }
        .frame(height: 30)
        .background(.bar)
    }
}

/// The image carried under the cursor while dragging. The live TabButton
/// has a transparent background, so a snapshot of it would let the tabs
/// underneath show through; this stands in with an opaque one.
private struct TabDragPreview: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(tab.title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .frame(width: 170, height: 30)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Reorders tabs live as the drag passes over each tab slot; the drop
/// itself just ends the drag, since the move already happened.
private struct TabReorderDelegate: DropDelegate {
    let tabID: UUID
    @Binding var draggedTabID: UUID?
    let store: BrowserStore

    func dropEntered(info: DropInfo) {
        guard let draggedTabID, draggedTabID != tabID else { return }
        MainActor.assumeIsolated {
            withAnimation {
                store.moveTab(id: draggedTabID, over: tabID)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTabID = nil
        return true
    }
}

private struct TabButton: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool
    @State private var isHovering = false
    @State private var isTitleCutOff = false
    @AppStorage(Theme.storageKey) private var theme = Theme.monochrome

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if tab.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Text(tab.title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .background { TitleFitReader(title: tab.title, isCutOff: $isTitleCutOff) }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            // Not on the whole tab: the close button has its own.
            .help(isTitleCutOff ? tab.tooltip : "")
            Button(action: { store.closeTab(tab) }) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isHovering || isSelected ? 1 : 0)
            .help("Close Tab")
        }
        .padding(.horizontal, 10)
        .frame(width: 170, height: 30)
        .background {
            if isSelected {
                theme.tabFill
            }
        }
        .overlay(alignment: .trailing) { Divider().frame(height: 16) }
        .contentShape(Rectangle())
        .onTapGesture { store.selectTab(tab) }
        .onHover { isHovering = $0 }
    }
}

/// Works out whether a tab's title is cut off, by comparing the width it
/// got with the width it needs. Goes behind the title and draws nothing.
struct TitleFitReader: View {
    let title: String
    @Binding var isCutOff: Bool

    var body: some View {
        GeometryReader { given in
            Text(title)
                .font(.callout)
                .lineLimit(1)
                .fixedSize()
                .hidden()
                .background {
                    GeometryReader { needed in
                        // Half a point of slack for rounding.
                        let cutOff = needed.size.width > given.size.width + 0.5
                        Color.clear
                            .onAppear { isCutOff = cutOff }
                            .onChange(of: cutOff) { _, cutOff in isCutOff = cutOff }
                    }
                }
        }
        .accessibilityHidden(true)
    }
}
