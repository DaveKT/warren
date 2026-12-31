import Foundation

/// Where Warren keeps bookmarks, history and the last session.
enum DataFolder {
    static var standard: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Warren", isDirectory: true)
    }
}
