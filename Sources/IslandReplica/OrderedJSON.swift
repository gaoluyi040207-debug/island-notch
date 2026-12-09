import Foundation

/// Minimal JSON model that keeps object key order and number spelling, so editing the user's
/// ~/.claude/settings.json changes only the entries we touch instead of re-sorting the whole file.
indirect enum OrderedJSON: Equatable {
    case object([(key: String, value: OrderedJSON)])
    case array([OrderedJSON])
    case string(String)
    case number(String) // raw literal, written back verbatim
    case bool(Bool)
    case null

    static func == (a: OrderedJSON, b: OrderedJSON) -> Bool {
        switch (a, b) {
        case let (.object(x), .object(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        case let (.array(x), .array(y)): return x == y
        case let (.string(x), .string(y)): return x == y
        case let (.number(x), .number(y)): return x == y
        case let (.bool(x), .bool(y)): return x == y
        case (.null, .null): return true
        default: return false
        }
    }

    // MARK: access

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var array: [OrderedJSON]? { if case .array(let a) = self { return a }; return nil }
    var isObject: Bool { if case .object = self { return true }; return false }

    subscript(key: String) -> OrderedJSON? {
        get {
            guard case .object(let entries) = self else { return nil }
            return entries.first { $0.key == key }?.value
        }
        set {
            guard case .object(var entries) = self else { return }
            if let i = entries.firstIndex(where: { $0.key == key }) {
                if let newValue { entries[i].value = newValue } else { entries.remove(at: i) }
            } else if let newValue {
                entries.append((key, newValue))
            }
            self = .object(entries)
        }
    }

    // MARK: parse

    struct ParseError: Error {}

    static func parse(_ data: Data) throws -> OrderedJSON {
        var p = Parser(bytes: Array(data))
        p.skipWS()
        let v = try p.value()
        p.skipWS()
        guard p.i == p.bytes.count else { throw ParseError() }
        return v
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        mutating func skipWS() {
            while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
        }

        mutating func expect(_ s: String) throws {
            for b in s.utf8 {
                guard i < bytes.count, bytes[i] == b else { throw ParseError() }
                i += 1
            }
        }

        mutating func value() throws -> OrderedJSON {
            guard i < bytes.count else { throw ParseError() }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1; skipWS()
                var entries: [(key: String, value: OrderedJSON)] = []
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(entries) }
                while true {
                    skipWS()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw ParseError() }
                    let k = try string()
                    skipWS(); try expect(":"); skipWS()
                    entries.append((k, try value()))
                    skipWS()
                    guard i < bytes.count else { throw ParseError() }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(entries) }
                    throw ParseError()
                }
            case UInt8(ascii: "["):
                i += 1; skipWS()
                var items: [OrderedJSON] = []
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    skipWS()
                    items.append(try value())
                    skipWS()
                    guard i < bytes.count else { throw ParseError() }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    throw ParseError()
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            default:
                let start = i
                while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
                guard i > start, let raw = String(bytes: bytes[start..<i], encoding: .utf8),
                      Double(raw) != nil else { throw ParseError() }
                return .number(raw)
            }
        }

        /// Decodes one JSON string literal (handles escapes and surrogate pairs via Foundation).
        mutating func string() throws -> String {
            let start = i
            i += 1
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "\\") { i += 2; continue }
                if bytes[i] == UInt8(ascii: "\"") { break }
                i += 1
            }
            guard i < bytes.count else { throw ParseError() }
            i += 1
            let literal = Data(bytes[start..<i])
            guard let s = try? JSONSerialization.jsonObject(with: literal, options: .fragmentsAllowed) as? String else {
                throw ParseError()
            }
            return s
        }
    }

    // MARK: serialize (2-space indent, like Claude Code writes it)

    func serialized() -> String {
        var out = ""
        write(&out, indent: 0)
        return out + "\n"
    }

    private func write(_ out: inout String, indent: Int) {
        let pad = String(repeating: "  ", count: indent + 1)
        let close = String(repeating: "  ", count: indent)
        switch self {
        case .object(let entries):
            if entries.isEmpty { out += "{}"; return }
            out += "{\n"
            for (n, e) in entries.enumerated() {
                out += pad + Self.quote(e.key) + ": "
                e.value.write(&out, indent: indent + 1)
                out += n == entries.count - 1 ? "\n" : ",\n"
            }
            out += close + "}"
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "[\n"
            for (n, v) in items.enumerated() {
                out += pad
                v.write(&out, indent: indent + 1)
                out += n == items.count - 1 ? "\n" : ",\n"
            }
            out += close + "]"
        case .string(let s): out += Self.quote(s)
        case .number(let raw): out += raw
        case .bool(let b): out += b ? "true" : "false"
        case .null: out += "null"
        }
    }

    private static func quote(_ s: String) -> String {
        var r = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": r += "\\\""
            case "\\": r += "\\\\"
            case "\n": r += "\\n"
            case "\r": r += "\\r"
            case "\t": r += "\\t"
            case _ where u.value < 0x20: r += String(format: "\\u%04x", u.value)
            default: r.unicodeScalars.append(u)
            }
        }
        return r + "\""
    }
}
