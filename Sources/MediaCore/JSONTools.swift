import Foundation

/// A JSON value that keeps what the system parser throws away: the order of
/// object members, and numbers exactly as written (no rounding of long IDs).
public indirect enum JSONValue: Equatable, Sendable {
    case object([JSONMember])
    case array([JSONValue])
    case string(String)
    /// The number's original text.
    case number(String)
    case bool(Bool)
    case null
}

public struct JSONMember: Equatable, Sendable {
    public var key: String
    public var value: JSONValue
}

public struct JSONError: LocalizedError, Equatable {
    public var message: String
    public var line: Int
    public var column: Int
    public var errorDescription: String? { "Line \(line), column \(column): \(message)" }
}

/// Rows and columns extracted from JSON, for CSV and Excel.
public struct JSONTable: Equatable, Sendable {
    public enum Cell: Equatable, Sendable {
        case empty
        case text(String)
        case number(String)
        case bool(Bool)

        public var string: String {
            switch self {
            case .empty: return ""
            case .text(let value), .number(let value): return value
            case .bool(let value): return value ? "true" : "false"
            }
        }
    }

    public var headers: [String]
    public var rows: [[Cell]]
    /// The property the rows were taken from, when the JSON wraps its list in an object.
    public var source: String?
    /// The column holding each record's key, when the JSON is an object of records keyed by ID.
    public var keyColumn: String?
}

public enum JSONTools {
    // MARK: Parsing

    public static func parse(_ text: String) throws -> JSONValue {
        var parser = Parser(bytes: Array(text.utf8))
        return try parser.document()
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0
        var depth = 0

        func error(_ message: String, at index: Int? = nil) -> JSONError {
            let stop = min(index ?? i, bytes.count)
            var line = 1, column = 1
            for byte in bytes[..<stop] {
                if byte == 0x0A {
                    line += 1
                    column = 1
                } else if byte & 0xC0 != 0x80 { // count characters, not UTF-8 continuation bytes
                    column += 1
                }
            }
            return JSONError(message: message, line: line, column: column)
        }

        mutating func skipSpace() {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
        }

        mutating func document() throws -> JSONValue {
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 } // byte-order mark
            skipSpace()
            guard i < bytes.count else { throw error("There is nothing to read") }
            let value = try self.value()
            skipSpace()
            guard i == bytes.count else { throw error("Unexpected text after the end of the JSON") }
            return value
        }

        mutating func value() throws -> JSONValue {
            guard i < bytes.count else { throw error("Expected a value, but the text ends here") }
            switch bytes[i] {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try number())
            case UInt8(ascii: "'"): throw error("Strings must use double quotes, not single quotes")
            default: throw error("Expected a value")
            }
        }

        mutating func literal(_ word: String) throws {
            let expected = Array(word.utf8)
            guard i + expected.count <= bytes.count, Array(bytes[i..<(i + expected.count)]) == expected else {
                throw error("Expected a value")
            }
            i += expected.count
        }

        mutating func nest() throws {
            depth += 1
            guard depth <= 512 else { throw error("The JSON is nested too deeply") }
        }

        mutating func object() throws -> JSONValue {
            try nest()
            defer { depth -= 1 }
            i += 1
            var members: [JSONMember] = []
            skipSpace()
            if i < bytes.count, bytes[i] == UInt8(ascii: "}") {
                i += 1
                return .object(members)
            }
            while true {
                skipSpace()
                guard i < bytes.count else { throw error("This object is never closed with '}'") }
                guard bytes[i] == UInt8(ascii: "\"") else {
                    throw error(bytes[i] == UInt8(ascii: "}") ? "Trailing comma before '}'" : "Expected a property name in double quotes")
                }
                let key = try string()
                skipSpace()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw error("Expected ':' after the property name") }
                i += 1
                skipSpace()
                members.append(JSONMember(key: key, value: try value()))
                skipSpace()
                guard i < bytes.count else { throw error("This object is never closed with '}'") }
                if bytes[i] == UInt8(ascii: ",") {
                    i += 1
                } else if bytes[i] == UInt8(ascii: "}") {
                    i += 1
                    return .object(members)
                } else {
                    throw error("Expected ',' or '}'")
                }
            }
        }

        mutating func array() throws -> JSONValue {
            try nest()
            defer { depth -= 1 }
            i += 1
            var items: [JSONValue] = []
            skipSpace()
            if i < bytes.count, bytes[i] == UInt8(ascii: "]") {
                i += 1
                return .array(items)
            }
            while true {
                skipSpace()
                guard i < bytes.count else { throw error("This list is never closed with ']'") }
                if bytes[i] == UInt8(ascii: "]") { throw error("Trailing comma before ']'") }
                items.append(try value())
                skipSpace()
                guard i < bytes.count else { throw error("This list is never closed with ']'") }
                if bytes[i] == UInt8(ascii: ",") {
                    i += 1
                } else if bytes[i] == UInt8(ascii: "]") {
                    i += 1
                    return .array(items)
                } else {
                    throw error("Expected ',' or ']'")
                }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count, let unit = UInt32(String(decoding: bytes[i..<(i + 4)], as: UTF8.self), radix: 16) else {
                throw error("\\u must be followed by four hexadecimal digits")
            }
            i += 4
            return unit
        }

        mutating func string() throws -> String {
            let start = i
            i += 1
            var out: [UInt8] = []
            while true {
                guard i < bytes.count else { throw error("This string is never closed with a double quote", at: start) }
                let byte = bytes[i]
                if byte == UInt8(ascii: "\"") {
                    i += 1
                    return String(decoding: out, as: UTF8.self)
                }
                if byte < 0x20 { throw error("A line break or control character inside a string must be written as \\n, \\t and so on") }
                if byte != UInt8(ascii: "\\") {
                    out.append(byte)
                    i += 1
                    continue
                }
                i += 1
                guard i < bytes.count else { throw error("This string is never closed with a double quote", at: start) }
                let escape = bytes[i]
                i += 1
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try hex4()
                    if (0xD800...0xDBFF).contains(code), i + 1 < bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                        // Two \u escapes that together make one character (emoji and the like).
                        let resume = i
                        i += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) {
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        } else {
                            i = resume
                        }
                    }
                    let scalar = Unicode.Scalar(code) ?? "\u{FFFD}" // a lone half cannot be stored: use the replacement character
                    out.append(contentsOf: Array(String(scalar).utf8))
                default:
                    throw error("'\\\(String(decoding: [escape], as: UTF8.self))' is not a valid escape", at: i - 2)
                }
            }
        }

        mutating func number() throws -> String {
            let start = i
            func digit(_ index: Int) -> Bool { index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 }
            if bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard digit(i) else { throw error("Expected a digit") }
            if bytes[i] == UInt8(ascii: "0") {
                i += 1
                if digit(i) { throw error("Numbers cannot start with a zero") }
            } else {
                while digit(i) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard digit(i) else { throw error("Expected a digit after the decimal point") }
                while digit(i) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard digit(i) else { throw error("Expected a digit in the exponent") }
                while digit(i) { i += 1 }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }
    }

    // MARK: Formatting

    /// `indent` is the text for one level ("  ", "\t", …); nil writes everything on one line.
    public static func format(_ value: JSONValue, indent: String?, sortKeys: Bool = false, escapeNonASCII: Bool = false) -> String {
        var out = ""
        func write(_ value: JSONValue, _ level: Int) {
            func newline(_ level: Int) {
                guard let indent else { return }
                out += "\n"
                for _ in 0..<level { out += indent }
            }
            switch value {
            case .object(let members):
                guard !members.isEmpty else {
                    out += "{}"
                    return
                }
                let ordered = sortKeys ? members.sorted { $0.key < $1.key } : members
                out += "{"
                for (index, member) in ordered.enumerated() {
                    if index > 0 { out += "," }
                    newline(level + 1)
                    out += encodeString(member.key, escapeNonASCII: escapeNonASCII)
                    out += indent == nil ? ":" : ": "
                    write(member.value, level + 1)
                }
                newline(level)
                out += "}"
            case .array(let items):
                guard !items.isEmpty else {
                    out += "[]"
                    return
                }
                out += "["
                for (index, item) in items.enumerated() {
                    if index > 0 { out += "," }
                    newline(level + 1)
                    write(item, level + 1)
                }
                newline(level)
                out += "]"
            case .string(let text): out += encodeString(text, escapeNonASCII: escapeNonASCII)
            case .number(let raw): out += raw
            case .bool(let flag): out += flag ? "true" : "false"
            case .null: out += "null"
            }
        }
        write(value, 0)
        return out
    }

    // MARK: Encode and decode

    /// Turns any text into a JSON string: quoted, with quotes, backslashes and line breaks escaped.
    public static func encodeString(_ text: String, escapeNonASCII: Bool = false) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 || (escapeNonASCII && scalar.value > 0x7E) {
                    for unit in String(scalar).utf16 { out += "\\u" + String(repeating: "0", count: 4 - String(unit, radix: 16).count) + String(unit, radix: 16) }
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// Turns a JSON string back into plain text. The surrounding quotes may be left off.
    public static func decodeString(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw JSONError(message: "There is nothing to read", line: 1, column: 1) }
        if trimmed.hasPrefix("\"") {
            guard case .string(let decoded) = try parse(trimmed) else {
                throw JSONError(message: "This is not a single JSON string", line: 1, column: 1)
            }
            return decoded
        }
        // No quotes around it: treat the whole text as the inside of a string.
        do {
            guard case .string(let decoded) = try parse("\"" + trimmed + "\"") else { return trimmed }
            return decoded
        } catch {
            throw JSONError(message: "This is not an encoded JSON string. It should look like \"line one\\nline two\".", line: 1, column: 1)
        }
    }

    // MARK: Table

    /// Whether an object is really a set of records keyed by ID, such as
    /// `{"a1": {"date": …, "to": …}, "b2": {"date": …, "to": …}}` (the shape Firebase exports).
    /// Every value must be an object, and the records must share fields; an ordinary
    /// object with a few unrelated sub-objects (settings, say) is left as one row.
    static func keyedRecords(_ members: [JSONMember]) -> [(key: String, fields: [JSONMember])]? {
        guard members.count >= 2 else { return nil }
        var records: [(key: String, fields: [JSONMember])] = []
        var seen: [String: Int] = [:]
        for member in members {
            guard case .object(let fields) = member.value else { return nil }
            records.append((member.key, fields))
            for name in Set(fields.map(\.key)) { seen[name, default: 0] += 1 }
        }
        // At least one field has to appear in most of the records.
        guard let mostCommon = seen.values.max(), mostCommon * 2 > records.count else { return nil }
        return records
    }

    /// Finds the rows in a JSON document: a list at the top; an object of records keyed
    /// by ID (the key becomes an `id` column); or the longest list of objects inside a
    /// wrapping object such as `{"data": [...]}`. Otherwise the whole thing is one row.
    public static func table(from root: JSONValue, flatten: Bool = true) -> JSONTable {
        var items = [root]
        var source: String?
        var keys: [String]?
        var keyColumn: String?
        switch root {
        case .array(let list):
            items = list
        case .object(let members):
            if let records = keyedRecords(members) {
                items = records.map { .object($0.fields) }
                keys = records.map(\.key)
                // Called "id", unless the records already have a field of that name.
                let taken = Set(records.flatMap { $0.fields.map(\.key) })
                keyColumn = ["id", "key", "_key"].first { !taken.contains($0) } ?? "__key"
                break
            }
            var best: (key: String, list: [JSONValue])?
            for member in members {
                guard case .array(let list) = member.value, !list.isEmpty else { continue }
                let objects = list.allSatisfy { if case .object = $0 { return true } else { return false } }
                if objects, list.count > (best?.list.count ?? 0) { best = (member.key, list) }
            }
            if let best {
                items = best.list
                source = best.key
            }
        default:
            break
        }

        var headers: [String] = []
        var index: [String: Int] = [:]
        var rows: [[JSONTable.Cell]] = []
        func put(_ cell: JSONTable.Cell, under header: String, in row: inout [JSONTable.Cell]) {
            let column: Int
            if let known = index[header] {
                column = known
            } else {
                column = headers.count
                index[header] = column
                headers.append(header)
            }
            if row.count <= column { row.append(contentsOf: Array(repeating: .empty, count: column + 1 - row.count)) }
            row[column] = cell
        }
        func cell(_ value: JSONValue) -> JSONTable.Cell {
            switch value {
            case .null: return .empty
            case .string(let text): return .text(text)
            case .number(let raw): return .number(raw)
            case .bool(let flag): return .bool(flag)
            case .array(let list):
                // A short list of plain values reads better joined; anything nested stays as JSON.
                var plain: [String] = []
                for item in list {
                    switch item {
                    case .object, .array: return .text(format(value, indent: nil))
                    default: plain.append(cell(item).string)
                    }
                }
                return .text(plain.joined(separator: ", "))
            case .object: return .text(format(value, indent: nil))
            }
        }
        func spread(_ members: [JSONMember], prefix: String, into row: inout [JSONTable.Cell]) {
            for member in members {
                let name = prefix.isEmpty ? member.key : prefix + "." + member.key
                if flatten, case .object(let inner) = member.value, !inner.isEmpty {
                    spread(inner, prefix: name, into: &row)
                } else {
                    put(cell(member.value), under: name, in: &row)
                }
            }
        }
        for (position, item) in items.enumerated() {
            var row: [JSONTable.Cell] = []
            if let keys, let keyColumn { put(.text(keys[position]), under: keyColumn, in: &row) }
            switch item {
            case .object(let members): spread(members, prefix: "", into: &row)
            case .array(let list):
                for (position, value) in list.enumerated() { put(cell(value), under: "\(position + 1)", in: &row) }
            default: put(cell(item), under: "value", in: &row)
            }
            rows.append(row)
        }
        // Later rows may have introduced columns that earlier rows lack.
        for position in rows.indices where rows[position].count < headers.count {
            rows[position].append(contentsOf: Array(repeating: .empty, count: headers.count - rows[position].count))
        }
        return JSONTable(headers: headers, rows: rows, source: source, keyColumn: keyColumn)
    }

    // MARK: CSV

    public static func csvText(_ table: JSONTable, delimiter: Character = ",") -> String {
        func field(_ text: String) -> String {
            let needsQuotes = text.contains(delimiter) || text.contains("\"") || text.contains("\n") || text.contains("\r")
                || text.hasPrefix(" ") || text.hasSuffix(" ")
            return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        var lines = [table.headers.map(field).joined(separator: String(delimiter))]
        for row in table.rows { lines.append(row.map { field($0.string) }.joined(separator: String(delimiter))) }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// `bom` adds the marker Excel needs to read accented and non-Latin text correctly.
    public static func csv(_ table: JSONTable, delimiter: Character = ",", bom: Bool = true) -> Data {
        var data = bom ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.append(Data(csvText(table, delimiter: delimiter).utf8))
        return data
    }
}
