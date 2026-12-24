//
//  URL+LegacyEncoding.swift
//  mtsk
//

import Foundation

extension URL {
    #if DEBUG
    /// Tests run on iOS 17+; this makes the source-string parsers below use
    /// the strict pre-17 rules so the iOS 15/16 path can be exercised.
    /// Task-local so parallel suites never see it.
    @TaskLocal static var simulatesPreIOS17Parsing = false
    #endif

    /// `URL(string:)` that accepts the same raw strings on iOS 15/16 as on 17+.
    ///
    /// Since iOS 17, `URL(string:)` percent-encodes invalid characters (raw
    /// CJK, spaces, `{}`, `|` ...). Earlier systems return nil instead, so a
    /// source URL like `.../discovestyle?source=番茄` never reached the network
    /// there (`ReaderError.invalidRequestInfo`). Strings the system accepts
    /// as-is are left untouched, keeping 17+ behavior byte-identical.
    init?(sourceString string: String, relativeTo base: URL? = nil) {
        if let url = URL.systemURL(string, relativeTo: base) {
            self = url
            return
        }
        guard let url = URL.systemURL(URL.encodingInvalidCharacters(in: string), relativeTo: base) else {
            return nil
        }
        self = url
    }

    private static func systemURL(_ string: String, relativeTo base: URL?) -> URL? {
        #if DEBUG
        if simulatesPreIOS17Parsing, #available(iOS 17.0, macOS 14.0, *),
           URL(string: string, encodingInvalidCharacters: false) == nil {
            return nil
        }
        #endif
        return URL(string: string, relativeTo: base)
    }

    /// RFC 3986 escape of every character a strict (pre-iOS 17) parser
    /// rejects. Valid `%XX` triplets are kept; a stray `%` becomes `%25`.
    /// `[` and `]` are only legal around an IP-literal host, and only the
    /// first `#` starts the fragment.
    static func encodingInvalidCharacters(in string: String) -> String {
        let scalars = Array(string.unicodeScalars)
        let authority = authorityRange(in: scalars)
        var output = String.UnicodeScalarView()
        var seenFragment = false
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            let keep: Bool
            switch scalar {
            case "%":
                keep = index + 2 < scalars.count
                    && isHexDigit(scalars[index + 1])
                    && isHexDigit(scalars[index + 2])
            case "#":
                keep = !seenFragment
                seenFragment = true
            case "[", "]":
                keep = authority?.contains(index) == true
            default:
                keep = isAllowed(scalar)
            }
            if keep {
                output.append(scalar)
            } else {
                for byte in String(scalar).utf8 {
                    output.append(contentsOf: String(format: "%%%02X", byte).unicodeScalars)
                }
            }
            index += 1
        }
        return String(output)
    }

    private static func authorityRange(in scalars: [Unicode.Scalar]) -> Range<Int>? {
        guard let colon = scalars.firstIndex(of: ":"),
              colon + 2 < scalars.count,
              scalars[colon + 1] == "/",
              scalars[colon + 2] == "/" else {
            return nil
        }
        let start = colon + 3
        let end = scalars[start...].firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? scalars.count
        return start..<end
    }

    private static func isHexDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "0"..."9", "a"..."f", "A"..."F": return true
        default: return false
        }
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9",
             "-", ".", "_", "~",
             ":", "/", "?", "@",
             "!", "$", "&", "'", "(", ")", "*", "+", ",", ";", "=":
            return true
        default:
            return false
        }
    }
}

extension URLComponents {
    /// `URLComponents(string:)` counterpart of `URL(sourceString:)`.
    init?(sourceString string: String) {
        if let components = URLComponents.systemComponents(string) {
            self = components
            return
        }
        guard let components = URLComponents.systemComponents(URL.encodingInvalidCharacters(in: string)) else {
            return nil
        }
        self = components
    }

    private static func systemComponents(_ string: String) -> URLComponents? {
        #if DEBUG
        if URL.simulatesPreIOS17Parsing, #available(iOS 17.0, macOS 14.0, *) {
            return URLComponents(string: string, encodingInvalidCharacters: false)
        }
        #endif
        return URLComponents(string: string)
    }
}
