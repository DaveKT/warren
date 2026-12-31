import Foundation

/// One entry in the bookmark tree: a bookmark (`urlString` set) or a
/// folder (`children` set). The optional `children` doubles as the
/// hierarchy key path for SwiftUI outline lists.
struct BookmarkNode: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var urlString: String? = nil
    var children: [BookmarkNode]? = nil

    var isFolder: Bool { children != nil }
    var address: GopherAddress? { urlString.flatMap(GopherAddress.parse) }

    static func bookmark(title: String, urlString: String) -> BookmarkNode {
        BookmarkNode(title: title, urlString: urlString)
    }

    static func folder(named name: String, children: [BookmarkNode] = []) -> BookmarkNode {
        BookmarkNode(title: name, children: children)
    }
}

@MainActor
final class BookmarkStore: ObservableObject {
    @Published private(set) var root: [BookmarkNode] = []

    private var file: DataFile

    /// Set when the bookmarks file couldn't be read, until the user is told.
    private var damagedFile: DamagedFile?

    /// On-disk format, versioned so the CLI and future migrations have
    /// a stable contract. Version 1 was a flat `[Bookmark]` array.
    private struct BookmarkFile: Codable {
        var version: Int
        var items: [BookmarkNode]
    }

    private struct LegacyBookmark: Codable {
        var id: UUID
        var title: String
        var urlString: String
    }

    init(folder: URL = DataFolder.standard) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = DataFile(url: folder.appendingPathComponent("bookmarks.json"))
        load()
    }

    func takeDamagedFile() -> DamagedFile? {
        defer { damagedFile = nil }
        return damagedFile
    }

    // MARK: - Queries

    func contains(_ address: GopherAddress) -> Bool {
        let url = address.urlString
        return firstNode(in: root) { Self.isBookmark($0, for: url) } != nil
    }

    /// Warren 1.0 saved some addresses in another form (IPv6 without its
    /// brackets), so compare them as they're written now.
    private static func isBookmark(_ node: BookmarkNode, for url: String) -> Bool {
        node.urlString == url || node.address?.urlString == url
    }

    /// Folders alone don't count.
    var hasBookmarks: Bool { firstNode(in: root) { !$0.isFolder } != nil }

    func node(withID id: UUID) -> BookmarkNode? {
        firstNode(in: root) { $0.id == id }
    }

    /// All folders flattened depth-first, with nesting depth for
    /// indented pickers and move menus.
    func flattenedFolders() -> [(id: UUID, name: String, depth: Int)] {
        var result: [(UUID, String, Int)] = []
        func walk(_ nodes: [BookmarkNode], depth: Int) {
            for node in nodes where node.isFolder {
                result.append((node.id, node.title, depth))
                walk(node.children ?? [], depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return result
    }

    // MARK: - Changes

    // Each takes the undo manager of the window it's made in, for ⌘Z.

    func addBookmark(title: String, address: GopherAddress, to folderID: UUID? = nil, undo: UndoManager?) {
        guard !contains(address) else { return }
        add(.bookmark(title: title, urlString: address.urlString), to: folderID, named: "Add Bookmark", undo: undo)
    }

    @discardableResult
    func addFolder(named name: String, to folderID: UUID? = nil, undo: UndoManager?) -> UUID {
        let folder = BookmarkNode.folder(named: name)
        add(folder, to: folderID, named: "New Folder", undo: undo)
        return folder.id
    }

    private func add(_ node: BookmarkNode, to folderID: UUID?, named name: String, undo: UndoManager?) {
        perform(.insert([Placement(node: node, folderID: folderID, index: .max)]), named: name, undo: undo)
    }

    /// Settings → General, for someone who removed them all.
    func restoreStarterBookmarks(undo: UndoManager?) {
        guard !hasBookmarks else { return }
        let placements = Self.starterBookmarks.map { Placement(node: $0, folderID: nil, index: .max) }
        perform(.insert(placements), named: "Restore Starter Bookmarks", undo: undo)
    }

    func remove(ids: Set<UUID>, undo: UndoManager?) {
        perform(.remove(ids), named: "Remove \(kind(of: ids))", undo: undo)
    }

    func remove(address: GopherAddress, undo: UndoManager?) {
        let url = address.urlString
        remove(ids: Set(allNodes(in: root).filter { Self.isBookmark($0, for: url) }.map(\.id)), undo: undo)
    }

    func rename(id: UUID, to title: String, undo: UndoManager?) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        perform(.rename(id, trimmed), named: "Rename \(kind(of: [id]))", undo: undo)
    }

    /// Moves nodes together, in the order they're listed, into `folderID`
    /// (nil = root), before the child now at `index` (nil = at the end).
    /// Anything inside a folder that's also moving stays in that folder.
    /// Moving a folder into itself or a descendant is refused.
    func move(ids: Set<UUID>, to folderID: UUID?, at index: Int? = nil, undo: UndoManager?) {
        let moving = topmost(ids, in: root)
        guard !moving.isEmpty else { return }
        if let folderID {
            guard node(withID: folderID)?.isFolder == true,
                  firstNode(in: moving, where: { $0.id == folderID }) == nil else { return }
        }
        let siblings = folderID.map { node(withID: $0)?.children ?? [] } ?? root
        let movingIDs = Set(moving.map(\.id))
        // Taking the nodes out shifts later siblings up.
        let target = min(max(index ?? siblings.count, 0), siblings.count)
        let position = siblings[..<target].filter { !movingIDs.contains($0.id) }.count
        let placements = moving.enumerated().map { offset, node in
            Placement(node: node, folderID: folderID, index: position + offset)
        }
        perform(.arrange(placements), named: "Move \(kind(of: movingIDs))", undo: undo)
    }

    /// "Bookmark", "Folder", or "Bookmarks" for several, for undo names.
    private func kind(of ids: Set<UUID>) -> String {
        let nodes = topmost(ids, in: root)
        guard nodes.count == 1 else { return "Bookmarks" }
        return nodes[0].isFolder ? "Folder" : "Bookmark"
    }

    // MARK: - Undo

    /// Where a node goes: a folder (nil = root) and a position in it.
    private struct Placement {
        var node: BookmarkNode
        var folderID: UUID?
        var index: Int
    }

    /// One change to the tree. Undo applies the opposite change, rather than
    /// putting back an old copy of the tree, since other windows may have
    /// changed the bookmarks since.
    private enum Change {
        case insert([Placement])
        case remove(Set<UUID>)
        case arrange([Placement])
        case rename(UUID, String)
    }

    private struct UndoStep {
        var change: Change
        var name: String
    }

    /// What can be undone in each open bookmark manager, oldest first. The
    /// manager is a sheet with an undo manager of its own, lost when it
    /// closes, so these are handed to its browser window then.
    private var managerSteps: [ObjectIdentifier: [UndoStep]] = [:]

    func managerOpened(undo: UndoManager) {
        managerSteps[ObjectIdentifier(undo)] = []
    }

    func managerClosed(undo: UndoManager, handingTo windowUndo: UndoManager?) {
        let steps = managerSteps.removeValue(forKey: ObjectIdentifier(undo)) ?? []
        undo.removeAllActions(withTarget: self)
        guard let windowUndo else { return }
        // One undo each, instead of all of them as this event's undo.
        let groupsByEvent = windowUndo.groupsByEvent
        if windowUndo.groupingLevel == 0 { windowUndo.groupsByEvent = false }
        for step in steps {
            windowUndo.beginUndoGrouping()
            register(step, in: windowUndo)
            windowUndo.endUndoGrouping()
        }
        windowUndo.groupsByEvent = groupsByEvent
    }

    private func perform(_ change: Change, named name: String, undo: UndoManager?) {
        guard let opposite = apply(change) else { return }
        save()
        // Registering the opposite while undoing makes it the redo action.
        if let undo { register(UndoStep(change: opposite, name: name), in: undo) }
    }

    private func register(_ step: UndoStep, in undo: UndoManager) {
        let key = ObjectIdentifier(undo)
        if !undo.isUndoing { managerSteps[key]?.append(step) }
        undo.registerUndo(withTarget: self) { [weak undo] store in
            MainActor.assumeIsolated {
                if undo?.isUndoing == true { _ = store.managerSteps[key]?.popLast() }
                store.perform(step.change, named: step.name, undo: undo)
            }
        }
        undo.setActionName(step.name)
    }

    /// Makes a change and returns its opposite, or nil if there was nothing
    /// to do.
    private func apply(_ change: Change) -> Change? {
        switch change {
        case .insert(let placements):
            let missing = placements.filter { node(withID: $0.node.id) == nil }
            guard !missing.isEmpty else { return nil }
            root = inserting(missing, into: root)
            return .remove(Set(missing.map(\.node.id)))

        case .remove(let ids):
            let removed = self.placements(of: ids)
            guard !removed.isEmpty else { return nil }
            removeAll(in: &root) { ids.contains($0.id) }
            return .insert(removed)

        case .arrange(let placements):
            let current = self.placements(of: Set(placements.map(\.node.id)))
            // As they are now: they may have been renamed since.
            let nodes = Dictionary(uniqueKeysWithValues: current.map { ($0.node.id, $0.node) })
            let moved = placements.compactMap { placement in
                nodes[placement.node.id].map {
                    Placement(node: $0, folderID: placement.folderID, index: placement.index)
                }
            }
            var changed = root
            removeAll(in: &changed) { nodes[$0.id] != nil }
            changed = inserting(moved, into: changed)
            guard changed != root else { return nil } // already there
            root = changed
            return .arrange(current)

        case .rename(let id, let title):
            guard let old = node(withID: id)?.title, old != title else { return nil }
            update(id: id, in: &root) { $0.title = title }
            return .rename(id, old)
        }
    }

    /// Puts nodes in place one by one. If a folder is gone, its nodes go to
    /// the end of the top level rather than being lost.
    private func inserting(_ placements: [Placement], into nodes: [BookmarkNode]) -> [BookmarkNode] {
        var nodes = nodes
        for placement in placements {
            if let folderID = placement.folderID {
                if firstNode(in: nodes, where: { $0.id == folderID && $0.isFolder }) != nil {
                    update(id: folderID, in: &nodes) { folder in
                        folder.children!.insert(placement.node, at: min(placement.index, folder.children!.count))
                    }
                } else {
                    nodes.append(placement.node)
                }
            } else {
                nodes.insert(placement.node, at: min(placement.index, nodes.count))
            }
        }
        return nodes
    }

    /// Where the topmost of these nodes are now, in list order.
    private func placements(of ids: Set<UUID>) -> [Placement] {
        func find(in nodes: [BookmarkNode], folderID: UUID?) -> [Placement] {
            nodes.enumerated().flatMap { index, node in
                ids.contains(node.id)
                    ? [Placement(node: node, folderID: folderID, index: index)]
                    : find(in: node.children ?? [], folderID: node.id)
            }
        }
        return find(in: root, folderID: nil)
    }

    // MARK: - Recursive helpers

    private func firstNode(in nodes: [BookmarkNode],
                           where predicate: (BookmarkNode) -> Bool) -> BookmarkNode? {
        for node in nodes {
            if predicate(node) { return node }
            if let found = firstNode(in: node.children ?? [], where: predicate) {
                return found
            }
        }
        return nil
    }

    private func allNodes(in nodes: [BookmarkNode]) -> [BookmarkNode] {
        nodes.flatMap { [$0] + allNodes(in: $0.children ?? []) }
    }

    private func removeAll(in nodes: inout [BookmarkNode],
                           where predicate: (BookmarkNode) -> Bool) {
        nodes.removeAll(where: predicate)
        for index in nodes.indices where nodes[index].children != nil {
            removeAll(in: &nodes[index].children!, where: predicate)
        }
    }

    private func update(id: UUID, in nodes: inout [BookmarkNode],
                        _ body: (inout BookmarkNode) -> Void) {
        for index in nodes.indices {
            if nodes[index].id == id {
                body(&nodes[index])
                return
            }
            if nodes[index].children != nil {
                update(id: id, in: &nodes[index].children!, body)
            }
        }
    }

    /// The nodes with these IDs in list order, leaving out any inside a
    /// folder that's also included.
    private func topmost(_ ids: Set<UUID>, in nodes: [BookmarkNode]) -> [BookmarkNode] {
        nodes.flatMap { ids.contains($0.id) ? [$0] : topmost(ids, in: $0.children ?? []) }
    }

    // MARK: - Persistence

    private func load() {
        var isLegacy = false
        let contents = file.read { data -> [BookmarkNode]? in
            let decoder = JSONDecoder()
            if let file = try? decoder.decode(BookmarkFile.self, from: data) { return file.items }
            guard let legacy = try? decoder.decode([LegacyBookmark].self, from: data) else { return nil }
            // Version 1 flat list: lift into root-level bookmark nodes.
            isLegacy = true
            return legacy.map { BookmarkNode(id: $0.id, title: $0.title, urlString: $0.urlString) }
        }
        switch contents {
        case .missing:
            root = Self.starterBookmarks
        case .read(let nodes):
            root = nodes // even when empty: the user removed them all
            if isLegacy { save() }
        case .damaged(let damaged):
            root = Self.starterBookmarks
            damagedFile = damaged
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(BookmarkFile(version: 2, items: root)) {
            file.write(data)
        }
    }

    static let starterBookmarks: [BookmarkNode] = [
        .bookmark(title: "Floodgap", urlString: "gopher://gopher.floodgap.com/1/"),
        .bookmark(title: "Quux", urlString: "gopher://gopher.quux.org/1/"),
        .bookmark(title: "SDF Public Access UNIX", urlString: "gopher://sdf.org/1/"),
        .bookmark(title: "Veronica-2 Search", urlString: "gopher://gopher.floodgap.com/7/v2/vs"),
    ]
}
