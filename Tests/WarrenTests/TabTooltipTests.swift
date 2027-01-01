import SwiftUI
import XCTest
@testable import Warren

/// Issue #12.
@MainActor
final class TabTooltipTests: XCTestCase {
    private let address = GopherAddress(host: "example.org", port: 70, typeChar: "0", selector: "/notes/a b.txt")

    private func tab(title: String) -> BrowserTab {
        let tab = BrowserTab()
        tab.history = [HistoryEntry(address: address, title: title)]
        tab.historyIndex = 0
        tab.content = .text("")
        tab.title = title
        return tab
    }

    func testShowsTheTitleAboveTheAddress() {
        XCTAssertEqual(tab(title: "a b.txt").tooltip, "a b.txt\n\(address.urlString)")
    }

    func testShowsAnAddressOnce() {
        XCTAssertEqual(tab(title: address.urlString).tooltip, address.urlString)
    }

    /// Go → Home leaves the page in the tab's history.
    func testLeavesOutTheAddressOnHome() {
        let tab = tab(title: "New Tab")
        tab.content = .home
        XCTAssertEqual(tab.tooltip, "New Tab")
    }

    private final class TitleModel: ObservableObject {
        @Published var title = ""
        @Published var isCutOff = false
    }

    /// A title laid out as in a tab, in about the room a tab gives it.
    private struct TitleView: View {
        @ObservedObject var model: TitleModel

        var body: some View {
            Text(model.title)
                .font(.callout)
                .lineLimit(1)
                .background { TitleFitReader(title: model.title, isCutOff: $model.isCutOff) }
                .frame(width: 115)
        }
    }

    func testNoticesWhenATitleIsCutOff() async {
        let model = TitleModel()
        model.title = "Short"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 30),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TitleView(model: model))
        defer { window.close() }

        // Each title in turn, as when a tab goes from page to page.
        for (title, expected) in [("Short", false), ("A title much too long to fit in a tab", true),
                                  ("An even longer title, also much too long to fit in a tab", true),
                                  ("Tiny", false)] {
            model.title = title
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(model.isCutOff, expected, title)
        }
    }
}
