import Foundation

/// What a Clear History took out of the history list, for the other places
/// that remember visits: tabs, closed tabs and the saved session.
enum ClearedHistory {
    case everything
    /// These addresses only. One still in the list from a visit outside the
    /// cleared range isn't included.
    case addresses(Set<String>)

    init(removed: [HistoryItem], remaining: [HistoryItem]) {
        let kept = Set(remaining.map { Self.normalized($0.urlString) })
        self = .addresses(Set(removed.map { Self.normalized($0.urlString) }).subtracting(kept))
    }

    func contains(_ urlString: String) -> Bool {
        switch self {
        case .everything: return true
        case .addresses(let cleared): return cleared.contains(Self.normalized(urlString))
        }
    }

    /// Warren 1.0 saved some addresses in another form (IPv6 without its
    /// brackets), so compare them as they're written now.
    private static func normalized(_ urlString: String) -> String {
        GopherAddress.parse(urlString)?.urlString ?? urlString
    }
}

/// Where a list's current item is after others were taken out: the same
/// item, or the nearest one before it. `kept` has the old positions of what
/// was left, in order; it isn't empty.
private func position(of current: Int, in kept: [Int]) -> Int {
    kept.lastIndex { $0 <= current } ?? 0
}

extension SessionSnapshot {
    /// The session without the cleared pages, nor the tabs and windows left
    /// with none. Nil when nothing is left.
    func removing(_ cleared: ClearedHistory) -> SessionSnapshot? {
        let windows = windows.compactMap { window -> Window? in
            let tabs = window.tabs.map { $0.removing(cleared) }
            let kept = tabs.indices.filter { tabs[$0] != nil }
            guard !kept.isEmpty else { return nil }
            return Window(frame: window.frame, tabs: tabs.compactMap { $0 },
                          selectedTab: position(of: window.selectedTab, in: kept))
        }
        return windows.isEmpty ? nil : SessionSnapshot(windows: windows)
    }
}

private extension SessionSnapshot.Tab {
    func removing(_ cleared: ClearedHistory) -> SessionSnapshot.Tab? {
        let kept = entries.indices.filter { !cleared.contains(entries[$0].url) }
        guard !kept.isEmpty else { return nil }
        var tab = self
        tab.entries = kept.map { entries[$0] }
        if historyIndex >= 0 { tab.historyIndex = position(of: historyIndex, in: kept) }
        return tab
    }
}

extension BrowserTab {
    /// Takes cleared pages out of the Back and Forward lists, with their
    /// scroll positions and pictures. The page on screen stays.
    func forget(_ cleared: ClearedHistory) {
        if case .everything = cleared {
            startedAtHome = false // nothing to go Back to, Home included
            snapshots[-1] = nil
        }
        let kept = history.indices.filter {
            ($0 == historyIndex && isOnPage) || !cleared.contains(history[$0].address.urlString)
        }
        guard kept.count < history.count else { return }

        var newIndex = [-1: -1] // Home, where the tab started
        for (new, old) in kept.enumerated() { newIndex[old] = new }
        func moved<Value>(_ values: [Int: Value]) -> [Int: Value] {
            Dictionary(uniqueKeysWithValues: values.compactMap { old, value in
                newIndex[old].map { ($0, value) }
            })
        }
        history = kept.map { history[$0] }
        scrollOffsets = moved(scrollOffsets)
        snapshots = moved(snapshots)

        let oldIndex = historyIndex
        historyIndex = kept.lastIndex { $0 <= oldIndex } ?? -1
        if history.isEmpty {
            startedAtHome = false // a blank tab again
        } else if historyIndex == -1 {
            startedAtHome = true // on Home, with only later pages left
        }
        // A page at a new index is drawn afresh, so it has to be put back
        // where it was scrolled to.
        switch content {
        case .menu, .text, .image: if historyIndex != oldIndex { pendingScrollRestore = scrollOffsets[historyIndex] }
        case .home, .error, .stopped: break
        }
    }
}
