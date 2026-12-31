import AppKit

/// Tells the user, once at launch, which data files couldn't be read and
/// where they were kept.
@MainActor
enum DamagedFileAlert {
    static func show(_ files: [DamagedFile], in window: NSWindow?) {
        guard !files.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = files.count == 1
            ? "Warren couldn't read \(files[0].original.lastPathComponent)."
            : "Warren couldn't read some of its files."
        alert.informativeText = files.map(explanation).joined(separator: "\n\n")
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show in Finder")

        func respond(_ response: NSApplication.ModalResponse) {
            guard response == .alertSecondButtonReturn else { return }
            NSWorkspace.shared.activateFileViewerSelecting(files.map { $0.keptAs ?? $0.original })
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    static func explanation(_ file: DamagedFile) -> String {
        let name = file.original.lastPathComponent
        if let kept = file.keptAs {
            return "The file \(name) is damaged, so Warren started a new one. "
                + "The old file was kept as \(kept.lastPathComponent)."
        }
        return "The file \(name) can't be opened or moved, so Warren left it as it is. "
            + "Changes won't be saved until the file is moved or repaired and Warren is reopened."
    }
}
