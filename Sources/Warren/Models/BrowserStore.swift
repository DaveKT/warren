import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A pending prompt for a type 7 (index-search) or type 2 (CSO) item.
struct SearchPrompt: Identifiable {
    let id = UUID()
    var address: GopherAddress
    var itemTitle: String
}

/// A file being saved to disk.
struct Download: Identifiable {
    let id = UUID()
    let name: String
    var received: Int64 = 0
    var task: Task<Void, Never>?

    /// "Downloading name… 12.3 MB". Gopher doesn't send a file's size, so
    /// there's no telling how much is left.
    var status: String {
        let size = received > 0 ? " " + ByteCountFormatter.string(fromByteCount: received, countStyle: .file) : ""
        return "Downloading \(name)…\(size)"
    }
}

/// A tab closed in this session, kept so it can be reopened with its
/// history and cached pages intact. Also serves as the undo target, so
/// its undo action can be dropped when it ages out of the list.
private final class ClosedTab {
    let tab: BrowserTab
    let index: Int

    init(tab: BrowserTab, index: Int) {
        self.tab = tab
        self.index = index
    }
}

/// The tabs and navigation state of one browser window.
@MainActor
final class BrowserStore: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var selectedTabID: UUID?
    @Published var addressBarText = ""
    @Published var searchPrompt: SearchPrompt?
    @Published var statusMessage = ""
    /// The menu link under the pointer ("Menu · gopher://…"), shown in a
    /// small overlay at the bottom of the page.
    @Published var linkHoverStatus: String?
    @Published var showHistoryManager = false
    @Published var showAddBookmark = false

    static let maxClosedTabs = 20
    @Published private var closedTabs: [ClosedTab] = []

    /// Find on Page (⌘F) for this window.
    private(set) lazy var finder = PageFinder(store: self)

    /// Two-finger swipe Back/Forward for this window.
    private(set) lazy var swipe = SwipeNavigator(store: self)

    /// The window's undo manager, shared with its text fields so ⌘Z
    /// undoes typing while editing and reopens closed tabs otherwise.
    weak var undoManager: UndoManager? {
        didSet {
            guard undoManager !== oldValue else { return }
            observeUndoGroups()
        }
    }

    /// Undo targets (closed-tab entries and their tabs) whose actions must
    /// be dropped once the current undo group closes; removing them while
    /// a group is open leaves dead steps on the undo stack. Held strongly
    /// until then, since UndoManager doesn't retain targets.
    private var pendingUndoRemovals: [AnyObject] = []
    private var undoGroupObserver: NSObjectProtocol?

    deinit {
        if let undoGroupObserver { NotificationCenter.default.removeObserver(undoGroupObserver) }
    }

    /// Global visit history; injected so it stays app-owned and shared
    /// across windows.
    let historyStore: HistoryStore?

    init(history: HistoryStore? = nil) {
        historyStore = history
        newTab()
    }

    var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    // MARK: - Tabs

    @discardableResult
    func newTab(select: Bool = true) -> BrowserTab {
        let tab = BrowserTab()
        tabs.append(tab)
        if select { selectTab(tab) }
        return tab
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        // Undo Close Tab brings the tab back showing its page, not the image.
        closeImage(in: tab)
        tab.snapshots.removeAll() // swipe pictures are too big to keep for a closed tab
        tabs.remove(at: index)
        if tabs.isEmpty {
            newTab()
        } else if selectedTabID == tab.id {
            selectTab(tabs[min(index, tabs.count - 1)])
        }
        // A blank tab has nothing worth bringing back.
        if !tab.history.isEmpty {
            rememberClosedTab(ClosedTab(tab: tab, index: index))
        }
    }

    /// Close Tab (⌘W) closes an open image before the tab itself.
    func closeSelectedTab() {
        guard let tab = selectedTab else { return }
        if tab.lightbox != nil {
            closeImage(in: tab)
        } else {
            closeTab(tab)
        }
    }

    var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// Reopen Closed Tab (⇧⌘T): brings back the most recently closed tab
    /// without going through the undo stack.
    func reopenLastClosedTab() {
        guard let entry = closedTabs.last else { return }
        removeUndoActions(for: entry)
        reopen(entry)
        undoManager?.setActionName("Reopen Closed Tab")
    }

    private func rememberClosedTab(_ entry: ClosedTab) {
        closedTabs.append(entry)
        if closedTabs.count > Self.maxClosedTabs {
            // The tab is about to be deallocated; any "close it again"
            // action from an earlier reopen must go with it.
            let old = closedTabs.removeFirst()
            removeUndoActions(for: old, old.tab)
        }
        undoManager?.registerUndo(withTarget: entry) { [weak self] entry in
            MainActor.assumeIsolated { self?.reopen(entry) }
        }
        undoManager?.setActionName("Close Tab")
    }

    private func reopen(_ entry: ClosedTab) {
        guard let position = closedTabs.firstIndex(where: { $0 === entry }) else { return }
        closedTabs.remove(at: position)

        // Closing the last tab leaves a blank one behind; take its place.
        if tabs.count == 1, tabs[0].history.isEmpty {
            tabs = [entry.tab]
        } else {
            tabs.insert(entry.tab, at: min(entry.index, tabs.count))
        }
        selectTab(entry.tab)

        // Registering the inverse while undoing makes it the redo action.
        undoManager?.registerUndo(withTarget: entry.tab) { [weak self] tab in
            MainActor.assumeIsolated { self?.closeTab(tab) }
        }
        undoManager?.setActionName("Close Tab")
    }

    /// Clear History: takes the cleared pages out of this window's tabs, and
    /// drops closed tabs that would reopen on one.
    func forget(_ cleared: ClearedHistory) {
        objectWillChange.send() // for the Back and Forward buttons
        for tab in tabs { tab.forget(cleared) }

        var kept: [ClosedTab] = []
        for entry in closedTabs {
            let tab = entry.tab
            let showsCleared = tab.isOnPage
                && tab.currentAddress.map { cleared.contains($0.urlString) } ?? false
            if !showsCleared { tab.forget(cleared) }
            if showsCleared || tab.history.isEmpty {
                removeUndoActions(for: entry, tab)
            } else {
                kept.append(entry)
            }
        }
        closedTabs = kept
    }

    private func removeUndoActions(for targets: AnyObject...) {
        guard let undoManager else { return }
        if undoManager.groupingLevel == 0 {
            for target in targets { undoManager.removeAllActions(withTarget: target) }
        } else {
            pendingUndoRemovals.append(contentsOf: targets)
        }
    }

    private func observeUndoGroups() {
        if let undoGroupObserver { NotificationCenter.default.removeObserver(undoGroupObserver) }
        undoGroupObserver = nil
        pendingUndoRemovals.removeAll()
        guard let undoManager else { return }
        undoGroupObserver = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidCloseUndoGroup, object: undoManager, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingUndoRemovals() }
        }
    }

    private func flushPendingUndoRemovals() {
        guard let undoManager, undoManager.groupingLevel == 0, !pendingUndoRemovals.isEmpty else { return }
        let entries = pendingUndoRemovals
        pendingUndoRemovals.removeAll()
        for target in entries { undoManager.removeAllActions(withTarget: target) }
    }

    func selectTab(_ tab: BrowserTab) {
        if let previous = selectedTab, previous !== tab { swipe.trimForBackground(previous) }
        selectedTabID = tab.id
        addressBarText = tab.currentAddress?.displayString ?? ""
        if tab.needsRestoredPage {
            tab.needsRestoredPage = false
            showHistoryEntry(tab)
        }
    }

    func selectNextTab() {
        guard tabs.count > 1,
              let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        selectTab(tabs[(index + 1) % tabs.count])
    }

    func selectPreviousTab() {
        guard tabs.count > 1,
              let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        selectTab(tabs[(index + tabs.count - 1) % tabs.count])
    }

    /// Drag-and-drop reordering: moves the dragged tab into the slot of
    /// the tab it is currently hovering over.
    func moveTab(id draggedID: UUID, over targetID: UUID) {
        guard draggedID != targetID,
              let from = tabs.firstIndex(where: { $0.id == draggedID }),
              let to = tabs.firstIndex(where: { $0.id == targetID }) else { return }
        tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    // MARK: - Session

    /// This store's window, for saving its frame and stacking order.
    weak var window: NSWindow? {
        didSet { applyPendingFrame() }
    }

    /// A restored window's saved frame, applied once the window exists.
    private var pendingFrame: CGRect?

    /// No tab in this window has been anywhere yet.
    var isPristine: Bool { tabs.allSatisfy { $0.history.isEmpty } }

    /// This window as saved in a session; nil when all its tabs are blank,
    /// which are left out like they are for Undo Close Tab.
    func sessionSnapshot() -> SessionSnapshot.Window? {
        var saved: [SessionSnapshot.Tab] = []
        var selected = 0
        for tab in tabs {
            let snapshot = tab.sessionSnapshot
            if tab.id == selectedTabID {
                // A blank selected tab hands selection to the tab before it.
                selected = snapshot == nil ? max(saved.count - 1, 0) : saved.count
            }
            if let snapshot { saved.append(snapshot) }
        }
        guard !saved.isEmpty else { return nil }
        return SessionSnapshot.Window(frame: window?.frame, tabs: saved, selectedTab: selected)
    }

    /// Replaces this window's tabs with a saved window's. Only the
    /// selected tab loads now; the others load when first shown.
    func restore(_ snapshot: SessionSnapshot.Window) {
        let restored = snapshot.tabs.compactMap(BrowserTab.init(restoring:))
        guard !restored.isEmpty else { return }
        tabs = restored
        selectTab(restored[min(max(snapshot.selectedTab, 0), restored.count - 1)])
        pendingFrame = snapshot.frame
        applyPendingFrame()
    }

    private func applyPendingFrame() {
        guard let window, let frame = pendingFrame else { return }
        pendingFrame = nil
        // Skip a frame from a display that's no longer connected.
        guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) else { return }
        window.setFrame(frame, display: true)
    }

    // MARK: - Navigation

    /// Entry point for the address bar.
    func submitAddressBar() {
        guard let address = GopherAddress.parse(addressBarText) else {
            statusMessage = "Not a valid Gopher address."
            return
        }
        open(address)
    }

    /// Entry point for gopher:// URLs handed to us by macOS — links
    /// clicked in Safari, PDFs, or other apps. Opens in a new tab, unless
    /// the current tab is still blank (e.g. a window macOS just created
    /// to receive the link).
    func openExternal(_ url: URL) {
        guard let address = GopherAddress.parse(url.absoluteString) else {
            statusMessage = "Not a valid Gopher address: \(url.absoluteString)"
            return
        }
        let reuseBlankTab = selectedTab?.history.isEmpty ?? false
        open(address, inNewTab: !reuseBlankTab)
    }

    /// Entry point for clicking a menu item. An image opens in a lightbox
    /// over the page unless it's going to a new tab.
    func open(item: GopherItem, inNewTab: Bool = false) {
        guard let address = item.address else { return }
        switch item.type {
        case .telnet, .tn3270:
            openTelnet(address)
        case .html:
            if openExternalURL(from: address, title: item.display, inNewTab: inNewTab) { return }
            open(address, title: item.display, inNewTab: inNewTab)
        case .search, .csoServer:
            searchPrompt = SearchPrompt(address: address, itemTitle: item.display)
        case .some(let t) where t.isBinaryDownload:
            download(address, title: item.display)
        case .none:
            download(address, title: item.display) // unknown type: save raw
        case .some(let t) where t.isImage && !inNewTab && selectedTab != nil:
            showImage(address, title: item.display)
        default:
            open(address, title: item.display, inNewTab: inNewTab)
        }
    }

    /// Navigates the current (or a new) tab to an address, pushing history.
    func open(_ address: GopherAddress, title: String? = nil, inNewTab: Bool = false) {
        // Addresses typed or followed directly can still be special types.
        if let type = address.type {
            if type == .search, address.searchQuery == nil {
                searchPrompt = SearchPrompt(address: address, itemTitle: title ?? "Search")
                return
            }
            if type.isBinaryDownload {
                download(address, title: title)
                return
            }
            if type == .telnet || type == .tn3270 {
                openTelnet(address)
                return
            }
            if type == .html, openExternalURL(from: address, title: title, inNewTab: inNewTab) { return }
        }

        let tab: BrowserTab
        if !inNewTab, let selected = selectedTab {
            tab = selected
            // Leaving the Home page of a blank tab: Back returns to it.
            if tab.history.isEmpty { tab.startedAtHome = true }
        } else {
            tab = newTab()
        }
        swipe.capturePage(of: tab)
        closeImage(in: tab)

        // Push onto history, discarding any forward entries (and their
        // remembered scroll offsets and pictures, since those indexes get
        // reused).
        if tab.historyIndex < tab.history.count - 1 {
            tab.history.removeSubrange((tab.historyIndex + 1)...)
            tab.scrollOffsets = tab.scrollOffsets.filter { $0.key < tab.history.count }
            tab.snapshots = tab.snapshots.filter { $0.key < tab.history.count }
        }
        tab.history.append(HistoryEntry(address: address, title: title ?? address.displayString))
        tab.historyIndex = tab.history.count - 1

        historyStore?.record(address: address, title: title ?? address.displayString)
        load(tab: tab, address: address)
    }

    func submitSearch(query: String) {
        guard let prompt = searchPrompt else { return }
        searchPrompt = nil
        var address = prompt.address
        address.searchQuery = query
        open(address, title: "\(prompt.itemTitle): \(query)")
    }

    /// Back closes an open image instead of leaving the page.
    func goBack() {
        guard let tab = selectedTab else { return }
        if tab.lightbox != nil {
            closeImage(in: tab)
            return
        }
        guard tab.canGoBack else { return }
        swipe.capturePage(of: tab)
        tab.historyIndex -= 1
        showHistoryEntry(tab)
    }

    func goForward() {
        guard let tab = selectedTab, tab.canGoForward else { return }
        swipe.capturePage(of: tab)
        closeImage(in: tab)
        tab.historyIndex += 1
        showHistoryEntry(tab)
    }

    /// Reloads the open image if there is one, otherwise the page.
    func reload() {
        guard let tab = selectedTab else { return }
        if tab.lightbox != nil {
            fetchImage(into: tab)
            return
        }
        guard let address = tab.currentAddress else { return }
        load(tab: tab, address: address)
    }

    /// Stop (⌘.): a page that hasn't arrived leaves the tab on its address
    /// with a note in place of the page. A page being reloaded stays up.
    func stopLoading() {
        guard let tab = selectedTab, tab.isLoading else { return }
        cancelLoad(of: tab)
        guard tab.history.indices.contains(tab.historyIndex) else { return }
        let entry = tab.history[tab.historyIndex]
        // Reload also works from Home (Go → Home), which isn't the page.
        if entry.content != nil, !tab.isShowingHome { return }
        tab.title = entry.title
        // Both belong to a page that isn't there. The offset was recorded
        // from the page before, which stays up during a load.
        tab.pendingScrollRestore = nil
        tab.scrollOffsets[tab.historyIndex] = nil
        tab.content = .stopped
    }

    func goHome() {
        guard let tab = selectedTab else { return }
        swipe.capturePage(of: tab)
        closeImage(in: tab)
        cancelLoad(of: tab)
        tab.content = .home
        tab.title = "New Tab"
        addressBarText = ""
    }

    private func showHistoryEntry(_ tab: BrowserTab) {
        // Back from the first page of a tab that started on Home.
        guard tab.history.indices.contains(tab.historyIndex) else {
            cancelLoad(of: tab)
            tab.content = .home
            tab.title = "New Tab"
            addressBarText = ""
            statusMessage = ""
            return
        }
        let entry = tab.history[tab.historyIndex]
        addressBarText = entry.address.displayString
        tab.title = entry.title
        tab.pendingScrollRestore = tab.scrollOffsets[tab.historyIndex]
        if let cached = entry.content {
            cancelLoad(of: tab)
            tab.content = cached
        } else {
            load(tab: tab, address: entry.address)
        }
    }

    // MARK: - Lightbox

    /// Shows an image linked from the current page in a lightbox over it,
    /// without navigating: the visit goes into History but not into the
    /// tab's back/forward list.
    func showImage(_ address: GopherAddress, title: String) {
        guard let tab = selectedTab else { return }
        historyStore?.record(address: address, title: title)
        setLightbox(Lightbox(address: address, title: title), in: tab)
        fetchImage(into: tab)
    }

    /// Fetches the tab's lightbox image: when it opens, and again for
    /// Reload or Try Again.
    func fetchImage(into tab: BrowserTab) {
        guard let address = tab.lightbox?.address else { return }
        tab.lightboxFetch?.cancel()
        tab.lightboxGeneration += 1
        let generation = tab.lightboxGeneration
        tab.lightbox?.state = .loading
        statusMessage = "Connecting to \(address.host)…"

        tab.lightboxFetch = Task {
            let state: Lightbox.State
            do {
                let data = try await GopherClient.fetch(address)
                if let image = NSImage(data: data) {
                    state = .loaded(image, data: data)
                } else {
                    state = .failed("The server sent something that isn't an image Warren can show.")
                }
            } catch is CancellationError {
                return
            } catch {
                state = .failed(error.localizedDescription)
            }

            guard tab.lightboxGeneration == generation else { return } // closed or superseded
            tab.lightbox?.state = state
            tab.lightboxFetch = nil
            if case .loaded = state {
                // As for a page: History lists it by name, not by link text.
                historyStore?.updateTitle(for: address, title: Self.title(for: address))
            }
            statusMessage = ""
        }
    }

    /// Closes the tab's image, if it has one, uncovering the page.
    func closeImage(in tab: BrowserTab) {
        guard let lightbox = tab.lightbox else { return }
        tab.lightboxGeneration += 1 // drop any fetch still in flight
        tab.lightboxFetch?.cancel()
        tab.lightboxFetch = nil
        if case .loading = lightbox.state { statusMessage = "" }
        setLightbox(nil, in: tab)
    }

    /// Back, Reload, and Close Tab change what they do while an image is
    /// open; the menus and toolbar watch this store, not the tab.
    ///
    /// The image fades in and out here rather than with an implicit
    /// animation in the view, which would also fade one tab's image over
    /// another tab's page when switching tabs.
    private func setLightbox(_ lightbox: Lightbox?, in tab: BrowserTab) {
        objectWillChange.send()
        if lightbox != nil { linkHoverStatus = nil } // the link under the pointer is covered
        withAnimation(.easeOut(duration: 0.15)) { tab.lightbox = lightbox }
    }

    // MARK: - Loading

    /// Drops the tab's load, if there is one, and closes its connection.
    private func cancelLoad(of tab: BrowserTab) {
        tab.loadGeneration += 1
        tab.loadTask?.cancel()
        tab.loadTask = nil
        guard tab.isLoading else { return }
        tab.isLoading = false
        statusMessage = ""
    }

    private func load(tab: BrowserTab, address: GopherAddress) {
        tab.loadTask?.cancel()
        tab.loadGeneration += 1
        let generation = tab.loadGeneration
        tab.isLoading = true
        if selectedTabID == tab.id {
            addressBarText = address.displayString
        }
        statusMessage = "Connecting to \(address.host)…"

        tab.loadTask = Task {
            let content: TabContent
            var pageTitle: String? = nil
            do {
                let data = try await GopherClient.fetch(address)
                switch address.type {
                case .menu, .search, .redundant, .none:
                    content = .menu(GopherMenuParser.parse(data))
                case .some(let t) where t.isImage:
                    content = .image(data)
                case .csoServer:
                    content = .text(GopherText.decode(data))
                default:
                    content = .text(GopherText.decodeTextFile(data))
                }
                pageTitle = Self.title(for: address)
            } catch is CancellationError {
                return
            } catch {
                content = .error(error.localizedDescription)
            }

            guard tab.loadGeneration == generation else { return } // superseded
            tab.loadTask = nil
            tab.isLoading = false
            tab.content = content
            if let pageTitle { tab.title = pageTitle }
            // Still the current entry, or the load would have been
            // superseded, but clearing history can have moved it.
            if tab.history.indices.contains(tab.historyIndex) {
                tab.history[tab.historyIndex].content = content
                if let pageTitle {
                    tab.history[tab.historyIndex].title = pageTitle
                } else {
                    // It failed: not the title of the page before.
                    tab.title = tab.history[tab.historyIndex].title
                }
            }
            if let pageTitle {
                historyStore?.updateTitle(for: address, title: pageTitle)
            }
            statusMessage = ""
        }
    }

    private static func title(for address: GopherAddress) -> String {
        if let query = address.searchQuery { return "Search: \(query)" }
        let component = address.selector
            .split(separator: "/", omittingEmptySubsequences: true).last.map(String.init)
        if let component, !component.isEmpty { return component }
        return address.host
    }

    // MARK: - Special item types

    private func openTelnet(_ address: GopherAddress) {
        guard let url = Self.telnetURL(for: address) else {
            statusMessage = "Not a valid telnet address."
            return
        }
        askToOpen(url)
    }

    /// RFC 1436 type 8/T: the selector, if present, is the login account.
    static func telnetURL(for address: GopherAddress) -> URL? {
        var s = "telnet://"
        if !address.selector.isEmpty { s += "\(address.selector)@" }
        s += "\(address.urlHost):\(address.port)"
        return URL(string: s)
    }

    /// For type h items whose selector is "URL:http://...". Returns false
    /// when the selector isn't a link after all, so it's fetched as a page.
    private func openExternalURL(from address: GopherAddress, title: String?, inNewTab: Bool) -> Bool {
        guard Self.holdsLink(address) else { return false }
        let raw = String(address.selector.dropFirst(4))
        guard let url = URL(string: raw), let scheme = url.scheme else { return false }
        switch LinkPolicy(scheme: scheme) {
        case .open:
            NSWorkspace.shared.open(url)
        case .openInWarren:
            // Without the slashes, parse would take the scheme for a host.
            // A link to another link is refused: a server could nest
            // thousands, and following them all would crash Warren.
            if raw.lowercased().hasPrefix("gopher://"), let target = GopherAddress.parse(raw),
               !(target.type == .html && Self.holdsLink(target)) {
                open(target, title: title, inNewTab: inNewTab)
            } else {
                statusMessage = "Not a valid Gopher address."
            }
        case .askFirst:
            askToOpen(url)
        case .never:
            statusMessage = "Warren doesn't open \(scheme.lowercased()): links."
        }
        return true
    }

    /// The selector is a link ("URL:…") rather than a page on the server.
    private static func holdsLink(_ address: GopherAddress) -> Bool {
        address.selector.uppercased().hasPrefix("URL:")
    }

    /// Shows the whole address before handing it to another app.
    private func askToOpen(_ url: URL) {
        guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
            statusMessage = "No app on this Mac opens \(url.scheme ?? "these"): links."
            return
        }
        // Not during the click on the link: macOS holds back the keyboard
        // until the click is done with, so Return and Esc wouldn't work.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                if LinkAlert.confirms(url) { NSWorkspace.shared.open(url) }
            }
        }
    }

    // MARK: - Downloads

    /// Downloads in progress, oldest first.
    @Published private(set) var downloads: [Download] = []

    /// Asks where to save an item, then fetches it. `title` is its menu
    /// text, if it came from a menu.
    func download(_ address: GopherAddress, title: String?) {
        guard let url = askWhereToSave(address, title: title) else { return }
        startDownload(address, to: url)
    }

    /// Asks where to save the tab's open image, then writes the file that's
    /// already here, without fetching it again. The image stays open.
    func saveImage(in tab: BrowserTab) {
        guard let lightbox = tab.lightbox, case .loaded(_, let data) = lightbox.state,
              let url = askWhereToSave(lightbox.address, title: lightbox.title) else { return }
        Task { await save(data, to: url) }
    }

    func save(_ data: Data, to url: URL) async {
        do {
            try await GopherClient.save(data, to: url)
            statusMessage = "Saved \(url.lastPathComponent)."
        } catch {
            statusMessage = "Couldn't save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// The save dialog, suggesting the item's own file name. nil if the
    /// user cancels.
    private func askWhereToSave(_ address: GopherAddress, title: String?) -> URL? {
        let name = sanitizeFilename(address.fileName(title: title))
        let panel = NSSavePanel()
        panel.title = "Download from \(address.host)"
        panel.isExtensionHidden = false // show the whole file name
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Fetches a file straight to disk, showing its progress in the status
    /// bar. Closing the window doesn't end it.
    func startDownload(_ address: GopherAddress, to url: URL) {
        var download = Download(name: url.lastPathComponent)
        let id = download.id
        statusMessage = ""
        download.task = Task {
            var message: String
            do {
                try await GopherClient.download(address, to: url) { received in
                    Task { @MainActor in self.updateDownload(id, received: received) }
                }
                message = "Saved \(url.lastPathComponent)."
            } catch is CancellationError {
                message = "Download cancelled."
            } catch {
                message = "Download failed: \(error.localizedDescription)"
            }
            downloads.removeAll { $0.id == id }
            statusMessage = message
        }
        downloads.append(download)
    }

    func cancelDownload(_ id: Download.ID) {
        downloads.first { $0.id == id }?.task?.cancel()
    }

    private func updateDownload(_ id: Download.ID, received: Int64) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return } // finished
        downloads[index].received = received
    }

    private func sanitizeFilename(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "download" : cleaned
    }
}
