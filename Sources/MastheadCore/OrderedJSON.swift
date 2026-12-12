import Foundation

/// JSON that keeps object keys in file order, so editing ~/.claude/settings.json changes only what we touch.
public indirect enum OrderedJSON: Equatable, Sendable {
    case object([Member])
    case array([OrderedJSON])
    case string(String)
    /// The number exactly as written, so 1.0 stays 1.0.
    case number(String)
    case bool(Bool)
    case null

    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: OrderedJSON

        public init(_ key: String, _ value: OrderedJSON) {
            self.key = key
            self.value = value
        }
    }

    public static let emptyObject = OrderedJSON.object([])

    public subscript(key: String) -> OrderedJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    /// Sets or removes a key. An existing key keeps its place; a new key goes last.
    public mutating func set(_ key: String, _ value: OrderedJSON?) {
        guard case .object(var members) = self else { return }
        if let index = members.firstIndex(where: { $0.key == key }) {
            if let value {
                members[index].value = value
            } else {
                members.remove(at: index)
            }
        } else if let value {
            members.append(Member(key, value))
        }
        self = .object(members)
    }

    public var isObject: Bool {
        if case .object = self { return true }
        return false
    }

    public var members: [Member] {
        guard case .object(let members) = self else { return [] }
        return members
    }

    public var arrayValue: [OrderedJSON]? {
        guard case .array(let items) = self else { return nil }
        return items
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }
}

// MARK: - Parsing

extension OrderedJSON {
    public struct ParseError: Error, CustomStringConvertible, Equatable {
        public let message: String
        public let offset: Int

        public var description: String { "\(message) at byte \(offset)" }
    }

    public static func parse(_ text: String) throws -> OrderedJSON {
        var parser = Parser(bytes: Array(text.utf8))
        parser.skipWhitespace()
        let value = try parser.parseValue()
        parser.skipWhitespace()
        guard parser.atEnd else { throw parser.failure("unexpected text after the JSON") }
        return value
    }
}

private struct Parser {
    let bytes: [UInt8]
    var index = 0

    var atEnd: Bool { index >= bytes.count }

    func failure(_ message: String) -> OrderedJSON.ParseError {
        OrderedJSON.ParseError(message: message, offset: index)
    }

    func peek(_ character: Character) -> Bool {
        index < bytes.count && bytes[index] == character.asciiValue
    }

    mutating func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
            index += 1
        }
    }

    mutating func parseValue() throws -> OrderedJSON {
        guard index < bytes.count else { throw failure("unexpected end of the JSON") }
        switch bytes[index] {
        case UInt8(ascii: "{"): return try parseObject()
        case UInt8(ascii: "["): return try parseArray()
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): try expect("true"); return .bool(true)
        case UInt8(ascii: "f"): try expect("false"); return .bool(false)
        case UInt8(ascii: "n"): try expect("null"); return .null
        default: return try parseNumber()
        }
    }

    mutating func expect(_ word: String) throws {
        let expected = Array(word.utf8)
        guard index + expected.count <= bytes.count, Array(bytes[index..<index + expected.count]) == expected else {
            throw failure("expected \(word)")
        }
        index += expected.count
    }

    mutating func parseObject() throws -> OrderedJSON {
        index += 1
        skipWhitespace()
        var members: [OrderedJSON.Member] = []
        if peek("}") {
            index += 1
            return .object(members)
        }
        while true {
            skipWhitespace()
            guard peek("\"") else { throw failure("expected a key in quotes") }
            let key = try parseString()
            skipWhitespace()
            guard peek(":") else { throw failure("expected ':'") }
            index += 1
            skipWhitespace()
            members.append(OrderedJSON.Member(key, try parseValue()))
            skipWhitespace()
            if peek(",") {
                index += 1
                continue
            }
            if peek("}") {
                index += 1
                return .object(members)
            }
            throw failure("expected ',' or '}'")
        }
    }

    mutating func parseArray() throws -> OrderedJSON {
        index += 1
        skipWhitespace()
        var items: [OrderedJSON] = []
        if peek("]") {
            index += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            items.append(try parseValue())
            skipWhitespace()
            if peek(",") {
                index += 1
                continue
            }
            if peek("]") {
                index += 1
                return .array(items)
            }
            throw failure("expected ',' or ']'")
        }
    }

    mutating func parseString() throws -> String {
        index += 1
        var output: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") {
                index += 1
                return String(decoding: output, as: UTF8.self)
            }
            if byte < 0x20 { throw failure("control character inside a string") }
            guard byte == UInt8(ascii: "\\") else {
                output.append(byte)
                index += 1
                continue
            }
            index += 1
            guard index < bytes.count else { break }
            let escape = bytes[index]
            index += 1
            switch escape {
            case UInt8(ascii: "\""): output.append(0x22)
            case UInt8(ascii: "\\"): output.append(0x5C)
            case UInt8(ascii: "/"): output.append(0x2F)
            case UInt8(ascii: "b"): output.append(0x08)
            case UInt8(ascii: "f"): output.append(0x0C)
            case UInt8(ascii: "n"): output.append(0x0A)
            case UInt8(ascii: "r"): output.append(0x0D)
            case UInt8(ascii: "t"): output.append(0x09)
            case UInt8(ascii: "u"):
                var code = try hex4()
                if (0xD800...0xDBFF).contains(code), index + 1 < bytes.count,
                   bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                    index += 2
                    let low = try hex4()
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                }
                let scalar = Unicode.Scalar(code) ?? "\u{FFFD}"
                output.append(contentsOf: Array(String(scalar).utf8))
            default:
                throw failure("unknown escape in a string")
            }
        }
        throw failure("string never ends")
    }

    mutating func hex4() throws -> UInt32 {
        guard index + 4 <= bytes.count,
              let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
            throw failure("bad \\u escape")
        }
        index += 4
        return value
    }

    mutating func parseNumber() throws -> OrderedJSON {
        let start = index
        let allowed = Set("+-0123456789.eE".utf8)
        while index < bytes.count, allowed.contains(bytes[index]) {
            index += 1
        }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        guard !text.isEmpty, Double(text) != nil else {
            index = start
            throw failure("expected a value")
        }
        return .number(text)
    }
}

// MARK: - Printing

extension OrderedJSON {
    /// Prints like JavaScript's `JSON.stringify(value, null, indent)`, which is how Claude Code writes settings.
    public func serialized(indent: Int = 2) -> String {
        var output = ""
        write(into: &output, level: 0, indent: indent)
        return output
    }

    /// The indent a JSON file already uses, so a rewrite keeps its look. Defaults to 2 spaces.
    public static func detectIndent(_ text: String) -> Int {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).dropFirst() {
            let spaces = line.prefix { $0 == " " }.count
            if spaces > 0 { return spaces }
        }
        return 2
    }

    private func write(into output: inout String, level: Int, indent: Int) {
        let pad = String(repeating: " ", count: (level + 1) * indent)
        let closingPad = String(repeating: " ", count: level * indent)
        switch self {
        case .null: output += "null"
        case .bool(let value): output += value ? "true" : "false"
        case .number(let text): output += text
        case .string(let value): output += Self.quoted(value)
        case .array(let items):
            if items.isEmpty {
                output += "[]"
                return
            }
            output += "[\n"
            for (offset, item) in items.enumerated() {
                output += pad
                item.write(into: &output, level: level + 1, indent: indent)
                output += offset < items.count - 1 ? ",\n" : "\n"
            }
            output += closingPad + "]"
        case .object(let members):
            if members.isEmpty {
                output += "{}"
                return
            }
            output += "{\n"
            for (offset, member) in members.enumerated() {
                output += pad + Self.quoted(member.key) + ": "
                member.value.write(into: &output, level: level + 1, indent: indent)
                output += offset < members.count - 1 ? ",\n" : "\n"
            }
            output += closingPad + "}"
        }
    }

    static func quoted(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output + "\""
    }
}
