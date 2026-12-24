import Foundation

/// Key ordering metadata for an already-validated JSON text. Scalar values
/// are never decoded here. Nested arrays/objects and escaped quotes delimit
/// keys; a duplicate key disables this optimization instead of assigning
/// discarded children to a different object.
enum JSONSourceObjectOrder {
    private static let accessLock = NSLock()
    private static let orderedKeysByObject = NSMapTable<NSDictionary, NSArray>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: [.strongMemory]
    )

    private struct Frame {
        let object: Int?
        var expectsKey: Bool
    }

    static func keys(in data: Data) -> [[String]]? {
        let bytes = Array(data)
        var objects: [[String]] = []
        var stack: [Frame] = []
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 123: // {
                objects.append([])
                stack.append(Frame(object: objects.count - 1, expectsKey: true))
            case 91: stack.append(Frame(object: nil, expectsKey: false))
            case 125, 93:
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            case 44:
                if !stack.isEmpty, stack[stack.count - 1].object != nil {
                    stack[stack.count - 1].expectsKey = true
                }
            case 34:
                let start = index
                index += 1
                while index < bytes.count {
                    if bytes[index] == 92 { index += 2; continue }
                    if bytes[index] == 34 { break }
                    index += 1
                }
                guard index < bytes.count else { return nil }
                if let frame = stack.last, frame.expectsKey, let object = frame.object {
                    guard let key = (try? JSONSerialization.jsonObject(
                        with: Data(bytes[start...index]), options: [.fragmentsAllowed])) as? String,
                          !objects[object].contains(key) else { return nil }
                    objects[object].append(key)
                    stack[stack.count - 1].expectsKey = false
                }
            default: break
            }
            index += 1
        }
        return stack.isEmpty ? objects : nil
    }

    /// Associates the scanner's preorder key lists with the original
    /// JSONSerialization NSDictionary instances. Keys are weak so stringifying
    /// one result does not extend the lifetime of the parsed JSON tree.
    @discardableResult
    static func register(_ sourceKeys: [[String]], in root: Any) -> Bool {
        var objectIndex = 0
        var complete = true

        func visit(_ value: Any) {
            if let dictionary = value as? NSDictionary {
                guard objectIndex < sourceKeys.count else {
                    complete = false
                    return
                }
                let keys = sourceKeys[objectIndex]
                objectIndex += 1
                accessLock.lock()
                orderedKeysByObject.setObject(keys as NSArray, forKey: dictionary)
                accessLock.unlock()
                for key in keys {
                    if let child = dictionary[key] { visit(child) }
                }
            } else if let array = value as? NSArray {
                for child in array { visit(child) }
            }
        }

        visit(root)
        return complete && objectIndex == sourceKeys.count
    }

    static func keys(for dictionary: NSDictionary) -> [String]? {
        accessLock.lock()
        defer { accessLock.unlock() }
        return orderedKeysByObject.object(forKey: dictionary)?.compactMap { $0 as? String }
    }

    static func containsDictionary(in value: Any) -> Bool {
        if value is NSDictionary { return true }
        if let array = value as? NSArray {
            return array.contains { containsDictionary(in: $0) }
        }
        if let array = value as? [Any] {
            return array.contains { containsDictionary(in: $0) }
        }
        return false
    }
}
