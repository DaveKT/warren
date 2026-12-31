import Foundation

/// A JSON file one of the stores keeps its data in. A file that's there but
/// can't be read is set aside under another name instead of being saved
/// over, since what's in it may still be recoverable.
struct DataFile {
    enum Contents<Value> {
        case missing
        case read(Value)
        case damaged(DamagedFile)
    }

    let url: URL
    /// False once a damaged file couldn't be moved out of the way: saving
    /// would replace it.
    private(set) var canSave = true

    init(url: URL) {
        self.url = url
    }

    /// Reads the file. `decode` returns nil when it makes no sense of it.
    mutating func read<Value>(_ decode: (Data) -> Value?) -> Contents<Value> {
        do {
            if let value = decode(try Data(contentsOf: url)) { return .read(value) }
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            // It's there, but can't be opened.
        }
        return .damaged(setAside())
    }

    func write(_ data: Data) {
        guard canSave else { return }
        try? data.write(to: url, options: .atomic)
    }

    private mutating func setAside() -> DamagedFile {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = url.deletingPathExtension().lastPathComponent
        let kept = url.deletingLastPathComponent()
            .appendingPathComponent("\(name)-damaged-\(formatter.string(from: Date())).\(url.pathExtension)")
        do {
            try FileManager.default.moveItem(at: url, to: kept)
            return DamagedFile(original: url, keptAs: kept)
        } catch {
            canSave = false
            return DamagedFile(original: url, keptAs: nil)
        }
    }
}

/// A data file that couldn't be read at launch, to tell the user about.
struct DamagedFile: Equatable {
    var original: URL
    /// Where it is now; nil when it couldn't be moved, so it's still in
    /// place and nothing will be saved over it.
    var keptAs: URL?
}
