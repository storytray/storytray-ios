import Foundation

/// Which addresses the player loads and opens.
enum AddressRules {
    /// The only hosts that may use plain http, for testing on your own computer
    /// (10.0.2.2 is your computer as seen from an Android emulator).
    static let localHosts: Set<String> = ["localhost", "127.0.0.1", "10.0.2.2"]

    private static let mediaPattern =
        #"^([Hh][Tt][Tt][Pp][Ss]://[^/?#\\\s]|[Hh][Tt][Tt][Pp]://([Ll][Oo][Cc][Aa][Ll][Hh][Oo][Ss][Tt]|127\.0\.0\.1|10\.0\.2\.2)(:[0-9]+)?([/?#]|\z))"#

    // A website name is required, and no "name@" in front of it, which can pass one site off as another.
    private static let linkPattern =
        #"^[Hh][Tt][Tt][Pp][Ss]?://(\[[0-9A-Fa-f:.]+\]|[^/?#\\\s@:\[\]]+)(:[0-9]*)?([/?#]|\z)"#

    // A link into an app: a type, a colon and something after it, with no spaces or control characters.
    private static let appLinkPattern = #"^[A-Za-z][A-Za-z0-9+.\-]*:[^\x00-\x20\x7f]+\z"#
    // Never opened, even when the app lists them. http and https only pass the website rule above.
    private static let refusedSchemes: Set<String> = [
        "http", "https", "javascript", "data", "file", "blob", "about", "content", "intent",
    ]

    /// A picture, video or poster address: https, or http from an exact local host.
    static func mediaURL(_ value: Any?) -> URL? {
        guard let text = value as? String,
              text.range(of: mediaPattern, options: .regularExpression) != nil,
              let url = parse(text),
              let host = url.host, !host.isEmpty
        else { return nil }
        // The system's own reading of the address has to agree with the pattern.
        switch url.scheme?.lowercased() {
        case "https": return url
        case "http": return localHosts.contains(host.lowercased()) && url.user == nil ? url : nil
        default: return nil
        }
    }

    /// A link that gets a button: http or https to a named website. Every other kind is ignored.
    static func linkURL(_ text: String?) -> URL? {
        guard let text, text.range(of: linkPattern, options: .regularExpression) != nil,
              let url = parse(text), url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    /// The link behind the story button: a web link, or a link of a type the app listed in `linkSchemes`.
    static func buttonURL(_ text: String?, schemes: [String]) -> URL? {
        if let web = linkURL(text) { return web }
        guard let text, text.range(of: appLinkPattern, options: .regularExpression) != nil,
              let scheme = text.split(separator: ":").first?.lowercased(),
              !refusedSchemes.contains(scheme),
              schemes.contains(where: { bareScheme($0) == scheme })
        else { return nil }
        return parse(text)
    }

    /// "MyApp://", "myapp:" and "myapp" all name the same type.
    private static func bareScheme(_ entry: String) -> String {
        var name = entry.lowercased()
        if name.hasSuffix("://") { name.removeLast(3) } else if name.hasSuffix(":") { name.removeLast() }
        return name
    }

    /// `URL(string:)` before iOS 17 refuses spaces and non-ASCII characters, so those are encoded first.
    private static func parse(_ text: String) -> URL? {
        if let url = URL(string: text) { return url }
        var allowed = CharacterSet(charactersIn: "!#$%&'()*+,/:;=?@[]-._~")
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:))
    }
}
