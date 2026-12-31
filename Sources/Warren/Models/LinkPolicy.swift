import Foundation

/// What Warren does with a link to something other than a Gopher item (a
/// menu line's `URL:` selector, or a telnet item), decided by its scheme.
/// The server writes these links, so only harmless ones open unasked.
enum LinkPolicy {
    /// Handed to macOS: web and mail links.
    case open
    /// A Gopher address, opened in the tab without going through macOS.
    case openInWarren
    /// Handed to macOS once the user has seen the address and agreed.
    case askFirst
    /// Reaches files on this Mac, or logs in to other computers.
    case never

    init(scheme: String) {
        switch scheme.lowercased() {
        case "http", "https", "mailto": self = .open
        case "gopher": self = .openInWarren
        case "file", "smb", "cifs", "afp", "nfs", "vnc", "ssh": self = .never
        default: self = .askFirst // telnet, tn3270, ftp, and any app's own
        }
    }
}
