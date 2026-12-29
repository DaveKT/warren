import AppKit
import SwiftUI

/// The bookmark manager's list: folders and bookmarks that can be dragged
/// into any order, into folders, and between them. It's an NSOutlineView
/// because SwiftUI's outline lists can't take drops both between rows and
/// onto a folder.
struct BookmarkOutline: NSViewRepresentable {
    let nodes: [BookmarkNode]
    @Binding var selection: Set<UUID>
    /// Moves bookmarks into a folder (nil = top level), before the child at
    /// an index (nil = at the end).
    let onMove: (Set<UUID>, UUID?, Int?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }

    /// A row's identity for NSOutlineView, which tracks items as objects.
    /// Kept for as long as its bookmark exists, wherever that moves to.
    final class Item: NSObject {
        let id: UUID
        var node: BookmarkNode
        weak var parent: Item?
        var children: [Item] = []

        init(node: BookmarkNode) {
            id = node.id
            self.node = node
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        static let dragType = NSPasteboard.PasteboardType("app.warren1436.Warren.bookmark")

        var parent: BookmarkOutline
        private var outline: NSOutlineView?
        private var shownNodes: [BookmarkNode] = []
        private var roots: [Item] = []
        private var items: [UUID: Item] = [:]
        /// Folders left open, including any inside a closed folder, which
        /// the outline view forgets when it reloads.
        private var openFolders: Set<UUID> = []
        /// Set while the list is changed from code, so the selection
        /// changes that causes aren't reported as the user's.
        private var isUpdating = false

        init(_ parent: BookmarkOutline) {
            self.parent = parent
        }

        func makeScrollView() -> NSScrollView {
            let outline = NSOutlineView()
            let column = NSTableColumn(identifier: .init("bookmark"))
            column.resizingMask = .autoresizingMask
            outline.addTableColumn(column)
            outline.outlineTableColumn = column
            outline.headerView = nil
            outline.style = .inset
            outline.allowsMultipleSelection = true
            outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            outline.setAccessibilityLabel("Bookmarks")
            outline.dataSource = self
            outline.delegate = self
            outline.registerForDraggedTypes([Self.dragType])
            outline.setDraggingSourceOperationMask(.move, forLocal: true)
            outline.setDraggingSourceOperationMask([], forLocal: false)

            let scrollView = NSScrollView()
            scrollView.documentView = outline
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            self.outline = outline
            return scrollView
        }

        // MARK: Showing the bookmarks

        func update() {
            guard let outline else { return }
            isUpdating = true
            defer { isUpdating = false }
            if parent.nodes != shownNodes {
                rebuild(from: parent.nodes)
                outline.reloadData()
                reopenFolders(in: roots)
            }
            showSelection()
        }

        private func rebuild(from nodes: [BookmarkNode]) {
            var kept: [UUID: Item] = [:]
            func build(_ nodes: [BookmarkNode], under parent: Item?) -> [Item] {
                nodes.map { node in
                    let item = items[node.id] ?? Item(node: node)
                    item.node = node
                    item.parent = parent
                    item.children = build(node.children ?? [], under: item)
                    kept[node.id] = item
                    return item
                }
            }
            roots = build(nodes, under: nil)
            items = kept
            shownNodes = nodes
        }

        /// Opening a folder reopens the ones inside it in turn.
        private func reopenFolders(in items: [Item]) {
            for item in items where openFolders.contains(item.id) { outline?.expandItem(item) }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard let item = notification.userInfo?["NSObject"] as? Item else { return }
            openFolders.insert(item.id)
            reopenFolders(in: item.children)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard let item = notification.userInfo?["NSObject"] as? Item else { return }
            // Closing a folder reports the open ones inside it first. Once
            // that's done, those are hidden, and stay open for next time.
            DispatchQueue.main.async { [weak self] in
                guard let self, let outline = self.outline, !outline.isItemExpanded(item),
                      item.parent.map({ outline.isItemExpanded($0) }) ?? true else { return }
                self.openFolders.remove(item.id)
            }
        }

        /// Selects what the manager says is selected, opening folders to
        /// show it, such as a new folder or bookmarks that were just moved.
        private func showSelection() {
            guard let outline else { return }
            let wanted = parent.selection.filter { items[$0] != nil }
            guard wanted != selectedIDs else { return }
            for id in wanted {
                var folders: [Item] = []
                var folder = items[id]?.parent
                while let current = folder {
                    folders.append(current)
                    folder = current.parent
                }
                for folder in folders.reversed() { outline.expandItem(folder) }
            }
            let rows = IndexSet(wanted.map { outline.row(forItem: items[$0]) }.filter { $0 >= 0 })
            outline.selectRowIndexes(rows, byExtendingSelection: false)
            if let first = rows.first { outline.scrollRowToVisible(first) }
        }

        private var selectedIDs: Set<UUID> {
            guard let outline else { return [] }
            return Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Item)?.id })
        }

        // MARK: Rows

        private func children(of item: Any?) -> [Item] {
            guard let item else { return roots }
            return (item as? Item)?.children ?? []
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            children(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Item)?.node.isFolder == true
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            (item as? Item)?.node.urlString == nil ? 28 : 40
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = (item as? Item)?.node else { return nil }
            let cell = outlineView.makeView(withIdentifier: BookmarkCell.identifier, owner: nil) as? BookmarkCell
                ?? BookmarkCell()
            cell.show(node)
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating else { return }
            parent.selection = selectedIDs
        }

        // MARK: Dragging

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let item = item as? Item else { return nil }
            let entry = NSPasteboardItem()
            entry.setString(item.id.uuidString, forType: Self.dragType)
            return entry
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                         proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            let dragged = draggedIDs(info)
            guard !dragged.isEmpty else { return [] }
            var folder = item as? Item
            if let target = folder, !target.node.isFolder {
                // Over a bookmark: go above or below it, whichever is nearer.
                let rect = outlineView.rect(ofRow: outlineView.row(forItem: target))
                let point = outlineView.convert(info.draggingLocation, from: nil)
                let siblings = children(of: target.parent)
                let position = siblings.firstIndex(of: target) ?? siblings.count
                folder = target.parent
                outlineView.setDropItem(folder, dropChildIndex: point.y < rect.midY ? position : position + 1)
            } else if folder == nil, index == NSOutlineViewDropOnItemIndex {
                // In the empty space below the list: the end of the top level.
                outlineView.setDropItem(nil, dropChildIndex: roots.count)
            }
            // A folder can't go inside itself.
            while let current = folder {
                if dragged.contains(current.id) { return [] }
                folder = current.parent
            }
            return .move
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                         item: Any?, childIndex index: Int) -> Bool {
            let dragged = draggedIDs(info)
            guard !dragged.isEmpty else { return false }
            parent.onMove(dragged, (item as? Item)?.id, index == NSOutlineViewDropOnItemIndex ? nil : index)
            return true
        }

        /// The bookmarks being dragged, if the drag began in this list.
        private func draggedIDs(_ info: NSDraggingInfo) -> Set<UUID> {
            guard let outline, info.draggingSource as? NSOutlineView === outline else { return [] }
            let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap {
                $0.string(forType: Self.dragType).flatMap(UUID.init(uuidString:))
            }
            return Set(ids.filter { items[$0] != nil })
        }
    }
}

/// A row in the bookmark manager: an icon and title, with the address
/// under a bookmark's title.
private final class BookmarkCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("BookmarkCell")

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let address = NSTextField(labelWithString: "")
    private var isFolder = false
    private var titleCentered: NSLayoutConstraint!
    private var titleAtTop: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        textField = title
        title.lineBreakMode = .byTruncatingTail
        address.font = .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize,
                                             weight: .regular)
        address.textColor = .secondaryLabelColor
        address.lineBreakMode = .byTruncatingTail
        for view in [icon, title, address] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(view)
        }
        titleCentered = title.centerYAnchor.constraint(equalTo: centerYAnchor)
        titleAtTop = title.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            address.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            address.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            address.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ node: BookmarkNode) {
        isFolder = node.isFolder
        title.stringValue = node.title
        address.stringValue = node.urlString ?? ""
        address.isHidden = node.urlString == nil
        icon.image = NSImage(systemSymbolName: isFolder ? "folder" : "bookmark",
                             accessibilityDescription: isFolder ? "Folder" : "Bookmark")
        titleCentered.isActive = false
        titleAtTop.isActive = false
        (address.isHidden ? titleCentered : titleAtTop)?.isActive = true
        updateIconColor()
    }

    /// The accent color would vanish into a selected row's fill.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateIconColor() }
    }

    private func updateIconColor() {
        if backgroundStyle == .emphasized {
            icon.contentTintColor = .alternateSelectedControlTextColor
        } else {
            icon.contentTintColor = isFolder ? .controlAccentColor : .secondaryLabelColor
        }
    }
}
