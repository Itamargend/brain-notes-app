import BrainMerge
import Foundation

/// Strict parser, validator, resolver, and canonical URL builder for Brain Notes note deep links:
/// - Custom URL scheme: `brainnotes://page/<repo-relative path without .md>`
/// - Zero-knowledge Universal Link: `https://brain-notes-app.vercel.app/open#<repo-relative path without .md>`
///   (putting the note path in the URL fragment `#` guarantees browsers never send the path over HTTP).
///
/// Any local app or web page can fire a custom URL scheme or Universal Link, so every incoming URL is treated as
/// untrusted input:
/// - Only the exact allowlisted scheme/host/path shapes with no credentials, port, or query string are accepted.
/// - Raw percent-encoded path segments are checked BEFORE decoding to block `%2f`, `%5c`, `%00`, `%2e`, `..`, `.`,
///   leading/trailing slashes, empty segments, and malformed percent escapes.
/// - Decoded paths are verified against `PathPolicy.isVisible`, `!FolderPlaceholder.isPlaceholder`, and `FileStore.nameFits`
///   so hidden/internal repo files (`.git`, `private/`, `_capture/`, `_trash/`, `_templates/`, `_folder.md`) can never be addressed.
/// - Resolution runs strictly against the already-synced local `SearchIndex` paths (never `FileManager` and never GitHub).
public struct NoteDeepLink: Sendable, Equatable {
    public static let scheme = "brainnotes"
    public static let host = "page"
    public static let universalLinkScheme = "https"
    public static let universalLinkHost = "brain-notes-app.vercel.app"
    public static let universalLinkPath = "/open"

    /// Repo-relative path without the `.md` extension (e.g. `projects/roadmap`).
    public let relativePath: String

    /// Candidate Markdown note path within the repo (`<relativePath>.md`).
    public var candidateNotePath: String { relativePath + ".md" }

    private init(validatedRelativePath: String) {
        self.relativePath = validatedRelativePath
    }

    /// Parses and strictly validates either a `brainnotes://page/<path>` custom-scheme link or a
    /// `https://brain-notes-app.vercel.app/open#<path>` zero-knowledge Universal Link.
    /// Returns `nil` for any malformed, disallowed, traversal, or hidden-path URL.
    public static func parse(_ url: URL) -> NoteDeepLink? {
        let rawString = url.absoluteString
        // Never allow query strings (including an empty trailing `?` before or after `#`).
        guard !rawString.contains("?") else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard components.user == nil,
              components.password == nil,
              components.port == nil,
              components.percentEncodedQuery == nil else {
            return nil
        }

        let schemeLower = components.scheme?.lowercased()
        let hostLower = components.host?.lowercased()

        if schemeLower == Self.scheme {
            // Custom scheme `brainnotes://page/<encoded-path>` forbids any fragment (`#`).
            guard hostLower == Self.host,
                  components.percentEncodedFragment == nil,
                  !rawString.contains("#") else {
                return nil
            }
            let rawPath = components.percentEncodedPath
            guard rawPath.hasPrefix("/") else { return nil }
            return parseEncodedRelativePath(Substring(rawPath.dropFirst()))
        }

        if schemeLower == Self.universalLinkScheme {
            // Zero-knowledge Universal Link `https://brain-notes-app.vercel.app/open#<encoded-path>`.
            guard hostLower == Self.universalLinkHost,
                  components.percentEncodedPath == Self.universalLinkPath,
                  let rawFragment = components.percentEncodedFragment,
                  !rawFragment.isEmpty,
                  !rawFragment.contains("#"),
                  let firstHash = rawString.firstIndex(of: "#"),
                  firstHash == rawString.lastIndex(of: "#") else {
                return nil
            }
            return parseEncodedRelativePath(Substring(rawFragment))
        }

        return nil
    }

    private static func parseEncodedRelativePath(_ encodedRelative: Substring) -> NoteDeepLink? {
        guard !encodedRelative.isEmpty,
              !encodedRelative.hasPrefix("/"),
              !encodedRelative.hasSuffix("/") else {
            return nil
        }

        let lowerEncoded = encodedRelative.lowercased()
        if lowerEncoded.contains("\\")
            || lowerEncoded.contains("%5c")
            || lowerEncoded.contains("%2f")
            || lowerEncoded.contains("%00") {
            return nil
        }

        let rawSegments = encodedRelative.split(separator: "/", omittingEmptySubsequences: false)
        guard !rawSegments.isEmpty else { return nil }

        var decodedSegments: [String] = []
        decodedSegments.reserveCapacity(rawSegments.count)

        for rawSeg in rawSegments {
            guard !rawSeg.isEmpty else { return nil }
            let lowerSeg = rawSeg.lowercased()
            if lowerSeg == "." || lowerSeg == ".." || lowerSeg == "%2e" || lowerSeg == "%2e%2e" || lowerSeg == ".%2e" || lowerSeg == "%2e." {
                return nil
            }
            guard hasWellFormedPercentEscapes(rawSeg),
                  let decoded = String(rawSeg).removingPercentEncoding else {
                return nil
            }
            guard !decoded.isEmpty,
                  decoded != ".",
                  decoded != "..",
                  !decoded.contains("/"),
                  !decoded.contains("\\"),
                  !decoded.utf8.contains(0) else {
                return nil
            }
            decodedSegments.append(decoded)
        }

        var relative = decodedSegments.joined(separator: "/")
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasSuffix("/") else { return nil }

        // Canonical format omits `.md`, while forgiving a single trailing `.md` if a caller passes a repo file path.
        if relative.lowercased().hasSuffix(".md") {
            let stripped = LinkResolver.dropExtension(relative)
            guard stripped != relative,
                  !stripped.isEmpty,
                  !stripped.hasPrefix("/"),
                  !stripped.hasSuffix("/") else {
                return nil
            }
            relative = stripped
        }

        let candidate = relative + ".md"
        guard PathPolicy.isVisible(candidate),
              !FolderPlaceholder.isPlaceholder(candidate),
              FileStore.nameFits(candidate) else {
            return nil
        }

        return NoteDeepLink(validatedRelativePath: relative)
    }

    /// Resolves this validated link strictly against an already-synced repo's indexed note paths.
    /// Prefers exact byte equality, then falls back to APFS-compatible case & NFC/NFD folding (`PathPolicy.sameLocation`).
    public func resolve(in indexedPaths: [String]) -> String? {
        let candidate = candidateNotePath
        if let exact = indexedPaths.first(where: { sameBytes($0, candidate) }),
           PathPolicy.isVisible(exact),
           !FolderPlaceholder.isPlaceholder(exact) {
            return exact
        }
        if let folded = indexedPaths.first(where: { PathPolicy.sameLocation($0, candidate) }),
           PathPolicy.isVisible(folded),
           !FolderPlaceholder.isPlaceholder(folded) {
            return folded
        }
        return nil
    }

    /// Builds a canonical `brainnotes://page/<encoded path without .md>` custom-scheme URL for a visible repo note path.
    public static func url(forPath path: String) -> URL? {
        guard let encoded = encodedRelativePath(forPath: path),
              let built = URL(string: "\(scheme)://\(host)/\(encoded)"),
              parse(built) != nil else {
            return nil
        }
        return built
    }

    /// Builds a canonical zero-knowledge Universal Link (`https://brain-notes-app.vercel.app/open#<encoded path without .md>`)
    /// for a visible repo note path. Tappable in apps that only linkify `https://` while keeping the path out of HTTP requests.
    public static func universalURL(forPath path: String) -> URL? {
        guard let encoded = encodedRelativePath(forPath: path),
              let built = URL(string: "\(universalLinkScheme)://\(universalLinkHost)\(universalLinkPath)#\(encoded)"),
              parse(built) != nil else {
            return nil
        }
        return built
    }

    private static func encodedRelativePath(forPath path: String) -> String? {
        guard PathPolicy.isVisible(path),
              !FolderPlaceholder.isPlaceholder(path),
              FileStore.nameFits(path) else {
            return nil
        }
        let stemPath = LinkResolver.dropExtension(path)
        let segments = stemPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty, segments.allSatisfy({ !$0.isEmpty }) else { return nil }
        return segments.map(encodeSegment).joined(separator: "/")
    }

    private static func hasWellFormedPercentEscapes(_ segment: Substring) -> Bool {
        let bytes = Array(segment.utf8)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25 { // '%'
                guard i + 2 < bytes.count, isASCIIHex(bytes[i + 1]), isASCIIHex(bytes[i + 2]) else {
                    return false
                }
                i += 3
            } else {
                i += 1
            }
        }
        return true
    }

    private static func isASCIIHex(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    /// Percent-encodes one path segment as UTF-8, leaving only RFC 3986 unreserved & safe path-segment ASCII bytes unescaped.
    private static func encodeSegment(_ segment: String) -> String {
        let hex: [UInt8] = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(segment.utf8.count)
        for b in segment.utf8 {
            if isUnreservedOrSafeSegmentASCII(b) {
                out.append(b)
            } else {
                out.append(0x25) // '%'
                out.append(hex[Int(b >> 4)])
                out.append(hex[Int(b & 0x0F)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func isUnreservedOrSafeSegmentASCII(_ b: UInt8) -> Bool {
        if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) { return true }
        switch b {
        case 0x2D, 0x2E, 0x5F, 0x7E: // - . _ ~
            return true
        default:
            return false
        }
    }
}
