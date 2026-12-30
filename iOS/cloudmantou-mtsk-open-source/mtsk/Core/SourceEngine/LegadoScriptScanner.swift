import Foundation

/// Finds script boundaries in a Legado rule. Indices always refer to the
/// original text. No rewriting, evaluation or parser state is shared.
enum LegadoScriptScanner {
    typealias Span = (range: Range<String.Index>, body: Range<String.Index>)

    static func templates(in text: String, inRequestURL: Bool = false) -> [Span] {
        var spans: [Span] = []
        var cursor = text.startIndex
        while let open = text.range(of: "{{", range: cursor..<text.endIndex),
              let span = template(in: text, openingAt: open.lowerBound, inRequestURL: inRequestURL) {
            spans.append(span)
            cursor = span.range.upperBound
        }
        return spans
    }

    private static func template(in text: String, openingAt start: String.Index, inRequestURL: Bool = false) -> Span? {
        let body = text.index(start, offsetBy: 2)
        let first = text[body...].drop(while: \.isWhitespace)
        // A rule inside a field template may start with an XPath descendant
        // axis. Its slashes must not consume the terminator as a JS comment.
        let selector = !inRequestURL && (first.hasPrefix("//") || first.hasPrefix("$.") || first.hasPrefix("$[")
            || (first.hasPrefix("@") && first.prefix(4).lowercased() != "@js:"))
        guard let end = boundary(.template, in: text, from: body, selector: selector) else { return nil }
        return (start..<text.index(end, offsetBy: 2), body..<end)
    }

    /// Only top-level tags start a script. CSS attributes, request options
    /// and inline expressions can contain marker text of their own.
    static func nextScript(in text: String, from start: String.Index, inRequestURL: Bool = false) -> Span? {
        var quote: Character?
        var depth = 0
        var cursor = start
        while cursor < text.endIndex {
            let i = cursor
            let c = text[i]
            text.formIndex(after: &cursor)
            if let current = quote {
                if c == "\\" && cursor < text.endIndex {
                    text.formIndex(after: &cursor)
                } else if c == current {
                    quote = nil
                }
            } else if c == "'" || c == "\"" || c == "`" {
                // An apostrophe is an ordinary URL path character. Quotes
                // inside selectors and request option objects still pair.
                if c != "'" || !inRequestURL || depth > 0 { quote = c }
            } else if depth == 0 && (c == "<" || c == "@") {
                let tag = text[i...].prefix(4).lowercased()
                if tag == "@js:" {
                    return (i..<text.endIndex, text.index(i, offsetBy: 4)..<text.endIndex)
                }
                if tag == "<js>" {
                    let body = text.index(i, offsetBy: 4)
                    guard let close = boundary(.tag, in: text, from: body) else { return nil }
                    return (i..<text.index(close, offsetBy: 5), body..<close)
                }
            } else if c == "{", text[cursor...].first == "{" {
                guard let span = template(in: text, openingAt: i, inRequestURL: inRequestURL) else { return nil }
                cursor = span.range.upperBound
            } else if c == "{" || (!inRequestURL && (c == "(" || c == "[")) {
                // A raw URL path or query is not a selector. Only the
                // request's option object and templates own nesting there.
                depth += 1
            } else if c == "}" || (!inRequestURL && (c == ")" || c == "]")) {
                depth = max(0, depth - 1)
            }
        }
        return nil
    }

    /// A template owns its nested rules. Its literals and comments must
    /// never contribute @put annotations to the surrounding field.
    static func nextPut(in text: String, from start: String.Index, javaScript: Bool) -> String.Index? {
        var cursor = start
        while let marker = text.range(of: "@put:{", options: .caseInsensitive, range: cursor..<text.endIndex) {
            if javaScript { return boundary(.put, in: text, from: cursor) }
            while let open = text.range(of: "{{", range: cursor..<marker.lowerBound) {
                guard let span = template(in: text, openingAt: open.lowerBound) else { return nil }
                cursor = span.range.upperBound
                if cursor > marker.lowerBound { break }
            }
            if cursor <= marker.lowerBound { return marker.lowerBound }
        }
        return nil
    }

    enum Boundary {
        case tag, template, replacement, put
    }

    private enum Token {
        case operand, memberAccess, control, expressionStart, statementStart
    }

    private enum Brace {
        case expression, statement, interpolation
    }

    /// Scan just enough JS lexical structure to protect delimiter-like
    /// text. Track nested template literals iteratively, even in long rules.
    static func boundary(_ marker: Boundary, in text: String, from start: String.Index,
                         selector: Bool = false) -> String.Index? {
        var cursor = start
        var braces: [Brace] = []
        var quote: Character?
        var interpolationDepth = 0
        var previous = Token.statementStart
        var controlParentheses: [Bool] = []
        var commentedClose: String.Index?
        var scanTemplates = marker == .tag || marker == .put
        var inClass = false
        while cursor < text.endIndex {
            let i = cursor
            let c = text[i]
            text.formIndex(after: &cursor)
            // Templates expand before JS execution. Their inner quotes
            // cannot close a string in the surrounding script.
            if scanTemplates, c == "{", text[cursor...].first == "{" {
                if let span = template(in: text, openingAt: i) {
                    cursor = span.range.upperBound
                    if quote == nil { previous = .operand }
                    continue
                }
                // Match templates(in:) on incomplete input and avoid
                // rescanning every suffix of an unclosed template.
                scanTemplates = false
            }
            if let current = quote {
                if c == "\\" {
                    if cursor < text.endIndex { text.formIndex(after: &cursor) }
                } else if current == "`", c == "$", text[cursor...].first == "{" {
                    braces.append(.interpolation)
                    interpolationDepth += 1
                    text.formIndex(after: &cursor)
                    quote = nil
                    previous = .expressionStart
                } else if current == "/" && c == "[" {
                    inClass = true
                } else if current == "/" && c == "]" {
                    inClass = false
                } else if c == current && !inClass {
                    quote = nil
                    previous = .operand
                }
                continue
            }

            if interpolationDepth == 0 {
                switch marker {
                case .tag where c == "<" && commentedClose != nil && text[i...].prefix(4).lowercased() == "<js>":
                    return commentedClose
                case .tag where c == "<" && text[i...].prefix(5).lowercased() == "</js>",
                     .template where c == "}" && braces.isEmpty && text[cursor...].first == "}",
                     .replacement where c == "#" && text[cursor...].first == "#",
                     .put where c == "@" && text[i...].prefix(6).lowercased() == "@put:{":
                    return i
                default: break
                }
            }
            if c.isWhitespace { continue }
            if c == "'" || c == "\"" || c == "`" {
                quote = c
            } else if c == "{" {
                // Remember what the closing brace finishes. A block after
                // if/else permits a new statement, an object is an operand.
                let block = previous == .statementStart || previous == .control
                braces.append(block ? .statement : .expression)
                previous = block ? .statementStart : .expressionStart
            } else if c == "}" {
                let closed = braces.popLast()
                if closed == .interpolation {
                    interpolationDepth -= 1
                    quote = "`"
                }
                previous = closed == .statement ? .statementStart : .operand
            } else if selector {
                continue
            } else if c == "/" {
                switch text[cursor...].first {
                case "/":
                    // A trailing comment may share a line with </js>.
                    // Prefer a real close on the next line, but never
                    // consume a subsequent script block as comment text.
                    while cursor < text.endIndex && !text[cursor].isNewline {
                        if marker == .tag, text[cursor] == "<" {
                            if let commentedClose, text[cursor...].prefix(4).lowercased() == "<js>" {
                                return commentedClose
                            }
                            if text[cursor...].prefix(5).lowercased() == "</js>" {
                                commentedClose = cursor
                            }
                        }
                        text.formIndex(after: &cursor)
                    }
                case "*":
                    text.formIndex(after: &cursor)
                    guard let end = text.range(of: "*/", range: cursor..<text.endIndex) else { return nil }
                    cursor = end.upperBound
                default:
                    // After an operand this is division, including "a / b".
                    if previous == .expressionStart || previous == .statementStart { quote = "/" }
                    previous = .expressionStart
                }
            } else if c.isLetter || c == "_" || c == "$" {
                while cursor < text.endIndex {
                    let next = text[cursor]
                    guard next.isLetter || next.isNumber || next == "_" || next == "$" else { break }
                    text.formIndex(after: &cursor)
                }
                if previous == .memberAccess {
                    previous = .operand
                    continue
                }
                switch text[i..<cursor] {
                case "if", "while", "for", "with", "switch", "catch":
                    previous = .control
                case "else", "do", "try", "finally":
                    previous = .statementStart
                case "return", "throw", "case", "typeof", "void", "delete", "in", "of", "yield", "await":
                    previous = .expressionStart
                default: previous = .operand
                }
            } else if c == "(" {
                controlParentheses.append(previous == .control)
                previous = .expressionStart
            } else if c == ")" {
                // A control condition can be followed by a regex statement.
                // A call or grouped expression can be followed by division.
                previous = controlParentheses.popLast() == true ? .statementStart : .operand
            } else if c == ";" {
                previous = .statementStart
            } else if c == "." {
                previous = .memberAccess
            } else if (c == "+" || c == "-") && text[cursor...].first == c {
                text.formIndex(after: &cursor)
            } else {
                previous = (c.isNumber || c == "]") ? .operand : .expressionStart
            }
        }
        return commentedClose
    }
}
