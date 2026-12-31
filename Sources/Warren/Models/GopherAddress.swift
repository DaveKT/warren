import Foundation
import Network

/// A fully qualified location in Gopherspace: host, port, item type,
/// selector string, and (for type 7 items) an optional search query.
/// URL form follows RFC 4266 ("The gopher URI Scheme").
struct GopherAddress: Hashable {
    var host: String
    var port: UInt16 = 70
    var typeChar: Character = "1"
    var selector: String = ""
    var searchQuery: String? = nil

    var type: GopherItemType? { GopherItemType(rawValue: typeChar) }

    /// Canonical gopher:// URL string (RFC 4266). The selector is
    /// percent-encoded; a search query is appended after an encoded tab (%09).
    var urlString: String {
        var s = "gopher://" + urlHost
        if port != 70 { s += ":\(port)" }
        s += "/\(typeChar)\(Self.encodeSelector(selector))"
        if let q = searchQuery, !q.isEmpty {
            s += "%09\(Self.encodeSelector(q))"
        }
        return s
    }

    /// The host as written in a URL. An IPv6 address needs brackets, or its
    /// colons read as a port's.
    var urlHost: String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }

    /// Human-friendly display string for the address bar.
    var displayString: String { urlString }

    /// The name to save this item under: the file name at the end of the
    /// selector, since a menu line's text often has more in it, such as the
    /// file's date and size. When the selector doesn't end in a file name
    /// ("/get?id=12"), the menu text is the better name.
    func fileName(title: String?) -> String {
        let last = lastComponent
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title.isEmpty { return last.isEmpty ? "download" : last }
        guard !last.isEmpty else { return title }
        // A file without an extension still counts if the line starts with it.
        return Self.title(title, startsWith: last) || Self.hasFileExtension(last) ? last : title
    }

    /// The name, without an extension, to save this page's text under: its
    /// title, or just the file name when the title is one with more after
    /// it, such as the date and size.
    func pageName(title: String) -> String {
        let last = lastComponent
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !last.isEmpty, Self.title(title, startsWith: last) else { return title }
        // The saved file gets its own .txt or .md. Others, like the .c of a
        // source file, say something about the page, so they stay.
        for ext in [".txt", ".text", ".md", ".markdown"]
        where last.lowercased().hasSuffix(ext) && last.count > ext.count {
            return String(last.dropLast(ext.count))
        }
        return last
    }

    /// The end of the selector: a file's or folder's own name.
    private var lastComponent: String {
        selector.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }

    /// The title is the name, alone or with a listing's other columns after
    /// it. A single space only counts after a name with an extension: "About
    /// this server" isn't a file called "About".
    private static func title(_ title: String, startsWith name: String) -> Bool {
        guard title.hasPrefix(name) else { return false }
        var rest = title.dropFirst(name.count)
        if rest.first == "/" { rest = rest.dropFirst() } // after a folder's name
        guard let next = rest.first else { return true }
        return next.isWhitespace
            && (hasFileExtension(name) || next == "\t" || rest.dropFirst().first?.isWhitespace == true)
    }

    /// Ends in something like ".pdf" or ".7z", but not a version (".2") or
    /// a query ("get.cgi?file=a.pdf").
    private static func hasFileExtension(_ name: String) -> Bool {
        guard !name.contains("?"), let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        return (1...8).contains(ext.count) && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && ext.contains(where: \.isLetter)
    }

    private static func encodeSelector(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "%\t?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Parses user input: a gopher:// URL, a bare host, `host:port`, or
    /// `host/1/some/selector`. Returns nil for input with no usable host, or
    /// with line breaks in the selector or search words.
    static func parse(_ input: String) -> GopherAddress? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let range = text.range(of: "gopher://", options: [.caseInsensitive, .anchored]) {
            text = String(text[range.upperBound...])
        } else if text.contains("://") {
            return nil // some other scheme; not ours
        }

        // Split authority from path.
        var authority = text
        var path = ""
        if let slash = text.firstIndex(of: "/") {
            authority = String(text[..<slash])
            path = String(text[text.index(after: slash)...])
        }
        guard !authority.isEmpty else { return nil }

        var host = authority
        var port: UInt16 = 70
        // IPv6 literal in brackets, or host[:port]
        if authority.hasPrefix("[") {
            if let close = authority.firstIndex(of: "]") {
                host = String(authority[authority.index(after: authority.startIndex)..<close])
                let rest = authority[authority.index(after: close)...]
                if rest.hasPrefix(":"), let p = UInt16(rest.dropFirst()) { port = p }
            }
        } else if authority.contains(":"), IPv6Address(authority) != nil {
            // An IPv6 address typed without brackets, or saved that way by
            // Warren 1.0. All of it is the host.
        } else if let colon = authority.lastIndex(of: ":") {
            let portPart = authority[authority.index(after: colon)...]
            if let p = UInt16(portPart) {
                host = String(authority[..<colon])
                port = p
            }
        }
        guard !host.isEmpty else { return nil }

        var address = GopherAddress(host: host, port: port)
        guard !path.isEmpty else { return address } // default: type 1, empty selector

        // First character of the path is the gopher item type.
        address.typeChar = path.first!
        var rawSelector = String(path.dropFirst())

        // Percent-encoded tab separates selector from search query (RFC 4266).
        if let tabRange = rawSelector.range(of: "%09", options: .caseInsensitive) {
            address.searchQuery = String(rawSelector[tabRange.upperBound...]).removingPercentEncoding
            rawSelector = String(rawSelector[..<tabRange.lowerBound])
        } else if let tab = rawSelector.firstIndex(of: "\t") {
            address.searchQuery = String(rawSelector[rawSelector.index(after: tab)...])
            rawSelector = String(rawSelector[..<tab])
        }
        address.selector = rawSelector.removingPercentEncoding ?? rawSelector
        guard !hasForbiddenCharacters(address.selector),
              !hasForbiddenCharacters(address.searchQuery ?? "") else { return nil }
        return address
    }

    /// A request is one line, so RFC 1436 allows no carriage return, line
    /// feed or NUL in it. With one, an address could send text of its own
    /// to any server. Checks scalars, since "\r\n" is a single Character.
    static func hasForbiddenCharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" }
    }
}
