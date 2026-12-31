import AppKit

/// Asks before a link is handed to another app, showing its whole address.
@MainActor
enum LinkAlert {
    /// Longer addresses get a box that scrolls. The server chooses the
    /// address, and a huge one would push the buttons off the screen.
    private static let longestInline = 200

    static func confirms(_ url: URL) -> Bool {
        run(make(for: url)) == .alertSecondButtonReturn
    }

    /// AppKit gives a Cancel button either Return, as the default button,
    /// or Esc. This one is the default, so Esc is added while it's up.
    static func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        let escape: UInt16 = 53
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == escape else { return event }
            alert.buttons[0].performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return alert.runModal()
    }

    static func make(for url: URL) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Open this link in another app?"
        alert.alertStyle = .warning
        let address = url.absoluteString
        if address.count <= longestInline {
            alert.informativeText = address
        } else {
            alert.informativeText = "This is its whole address:"
            alert.accessoryView = scrollingText(address)
        }
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        // Not automatic, even though it's the first button.
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        return alert
    }

    private static func scrollingText(_ text: String) -> NSView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        scrollView.borderType = .bezelBorder
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            // Otherwise it takes the focus, and the alert scrolls it to the
            // middle. The start, with the scheme, is what matters.
            textView.isSelectable = false
            textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            textView.string = text
        }
        return scrollView
    }
}
