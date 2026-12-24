import CryptoKit
import Foundation
import JavaScriptCore

struct XBSRefusalFormatObservation: Equatable, Sendable {
    let renderedText: String
    var utf8Count: Int { renderedText.utf8.count }
    var sha256: String { SHA256.hash(data: Data(renderedText.utf8)).map { String(format: "%02x", $0) }.joined() }
}

/// Formats the public body of a refused chapter without giving its response script the reader's
/// source session. The transport validates the actual transaction, body and headers before calling.
enum XBSRestrictedRefusalFormatter {
    private static let slot = DispatchSemaphore(value: 1)

    static func format(config: XBSActionConfig, body: Data, headers: [String: String],
                       pageIndex: Int?, offset: Int?, responseFormatType: String?) async -> XBSRefusalFormatObservation? {
        guard config.actionID == .chapterContent, body.count <= 2048,
              headers.count <= 2, headers.keys.allSatisfy({ ["content-type", "www-authenticate"].contains($0.lowercased()) }),
              let text = String(data: body, encoding: .utf8) else { return nil }
        let response: Any
        switch responseFormatType {
        case "json":
            guard let object = try? JSONSerialization.jsonObject(with: body) else { return nil }
            response = object
        case nil, "", "text", "string": response = text
        default: return nil
        }
        let source: String, name: String
        if config.usesLegacyJavaScript {
            guard let script = config.rule("responseJavascript"), let function = config.rule("responseFunction") else { return nil }
            source = script
            name = function
        } else {
            // DOM field extraction may require a document or the full source session.
            guard !XBSResponseParser.hasFieldRules(config), var script = config.jsParser?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !script.isEmpty else { return nil }
            if script.hasPrefix("@js:") { script.removeFirst(4) }
            source = XBSJSFunction.source(for: script)
            name = XBSJSFunction.name
        }
        guard source.utf8.count <= 65_536, name.utf8.count <= 128 else { return nil }
        var params: [String: Any] = ["actionID": config.actionID.rawValue, "queryInfo": [String: String](), "responseHeaders": headers]
        if let pageIndex { params["pageIndex"] = pageIndex }
        if let offset { params["offset"] = offset }
        var publicConfig = ["actionID": config.actionID.rawValue, "parserID": config.usesLegacyJavaScript ? "JS" : "DOM"]
        publicConfig["responseFormatType"] = responseFormatType
        guard let arguments = try? JSONSerialization.data(withJSONObject: [publicConfig, params, response]),
              let input = String(data: arguments, encoding: .utf8) else { return nil }

        // JSCore has no public synchronous cancellation API. A busy formatter never queues
        // another script, and a slow one cannot delay the host's authentication decision indefinitely.
        guard !Task.isCancelled, slot.wait(timeout: .now()) == .success else { return nil }
        return try? await JSSourceExecution.run(timeout: 0.25) {
            defer { slot.signal() }
            return evaluate(source: source, name: name, input: input)
        }
    }

    private static func evaluate(source: String, name: String, input: String) -> XBSRefusalFormatObservation? {
        let sha1: @convention(block) (String) -> String = { text in
            Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        guard let context = JSContext(),
              let prepare = context.evaluateScript(prepareArguments),
              let args = prepare.call(withArguments: [input, sha1]),
              let terminalText = context.evaluateScript(extractText) else { return nil }
        context.evaluateScript(source)
        guard context.exception == nil, let callback = context.objectForKeyedSubscript(name),
              let config = args.atIndex(0), let params = args.atIndex(1), let response = args.atIndex(2),
              let output = callback.call(withArguments: [config, params, response]), context.exception == nil,
              let result = terminalText.call(withArguments: [output]), context.exception == nil, result.isString,
              let text = result.toString(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n"))) == nil,
              !text.contains("<"), !text.contains(">"), !text.contains("://") else { return nil }
        return .init(renderedText: text)
    }

    // All three arguments, including the short-lived cache, live entirely in this invocation's VM.
    private static let prepareArguments = """
    (function(json, sha1) {
        const args = JSON.parse(json);
        const cache = new Map();
        args[1].nativeTool = Object.freeze({
            sha1Encode(value) { return typeof value === 'string' && value.length <= 4096 ? sha1(value) : null; },
            getCache(key) { return cache.has(key) ? cache.get(key) : null; },
            setCache(key, value) {
                if (typeof key === 'string' && key.length <= 128 && typeof value === 'string'
                    && value.length <= 4096 && (cache.size < 16 || cache.has(key))) cache.set(key, value);
            }
        });
        return args;
    })
    """

    // Capture the original reflection functions before loading the source script. Do not invoke
    // getters or convert a JS object to a bridged Foundation object to retrieve its display string.
    private static let extractText = """
    (function() {
        const keys = Reflect.ownKeys, descriptor = Object.getOwnPropertyDescriptor;
        return function(value) {
            if (value && typeof value === 'object') {
                const names = keys(value);
                let content = null;
                for (const name of names) {
                    const field = descriptor(value, name);
                    if (!field || !('value' in field)) return null;
                    if (name === 'content') content = field.value;
                    else if (name === 'success' && field.value === true) continue;
                    else if ((name === 'autoRequestMore' || name === 'more') && field.value === false) continue;
                    else return null;
                }
                value = content;
            }
            return typeof value === 'string' && value.length <= 512 ? value : null;
        };
    })()
    """
}
