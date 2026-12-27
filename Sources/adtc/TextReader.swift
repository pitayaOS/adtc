// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import DeviceTreeKit

/// A mistake in source text.
struct SourceError: Error, Equatable {
    var location: String
    var message: String
}

/// Reads source text into a tree.
struct TextReader {
    static let defaultMaximumFill = 16 << 20
    static let maximumIncludeDepth = 100
    static let defaultMaximumTextSize = 64 << 20

    /// Loads an included file by its name.
    ///
    /// The file may have no end, so the loader stops reading when it has more than `limit` bytes.
    typealias Loader = (
        _ name: String, _ includedBy: String, _ limit: Int
    ) throws(FileError) -> (name: String, bytes: [UInt8])

    /// What the checks found that needs the text.
    private(set) var findings = Findings()

    private var path = NodePath()

    private struct Source {
        var name: String
        var bytes: [UInt8]
        var offset = 0
        var line = 1
        var lineStart = 0
    }

    private var source: Source

    /// The files whose reading goes on after the current one, the outermost first.
    private var including: [Source] = []
    private let load: Loader
    private var fillLeft: Int
    private var textLeft: Int

    init(
        name: String,
        bytes: [UInt8],
        maximumFill: Int = defaultMaximumFill,
        maximumTextSize: Int = defaultMaximumTextSize,
        load: @escaping Loader
    ) {
        source = Source(name: name, bytes: bytes)
        fillLeft = maximumFill
        textLeft = maximumTextSize
        self.load = load
    }

    mutating func readTree() throws -> EditableDeviceTree {
        try skipSpace()
        guard take("/dts-v1/") else { throw error("syntax error: expected \"/dts-v1/;\"") }
        try expect(";")
        try skipSpace()
        let start = position
        let word: String?
        if take("/") {
            word = nil
        } else {
            word = try name(or: "the root node")
        }
        try expect("{")
        let root = try node(word: word, start: start, depth: 0)
        try skipSpace()
        guard current == nil else { throw error("syntax error: expected nothing after the root node") }
        return EditableDeviceTree(root: root)
    }

    // MARK: Nodes and properties

    /// Reads a node from after its `{` to its `;`.
    private mutating func node(
        word: String?, start: Position, depth: Int
    ) throws -> EditableDeviceTree.Node {
        guard depth <= DeviceTree.maximumDepth else {
            throw error("nodes are nested deeper than \(DeviceTree.maximumDepth) levels", at: start)
        }
        var node = EditableDeviceTree.Node()
        while try !accept("}") {
            let start = position
            let word = try name(or: "a property, a node or \"}\"")
            if try accept("{") {
                path.enter(word)
                node.children.append(try self.node(word: word, start: start, depth: depth + 1))
                path.leave()
                continue
            }
            guard node.children.isEmpty else {
                throw error("Properties must precede subnodes", at: start)
            }
            guard word.utf8.count <= DeviceTree.maximumPropertyNameLength else {
                throw error("the property name is longer than \(DeviceTree.maximumPropertyNameLength) bytes", at: start)
            }
            var property = EditableDeviceTree.Property(name: word)
            if try accept("=") {
                try readValue(into: &property)
                try expect(";")
            } else if try !accept(";") {
                throw error("syntax error: expected \"=\", \";\" or \"{\"")
            }
            node.properties.append(property)
        }
        try expect(";")
        if let word, node.name != nil, word != headingWord(for: node) {
            let path = path
            let location = location(start)
            findings.add(.nameProperties, .init(location: location,
                message: "\(path): the \"name\" property is \"\(shown(node.displayName))\", not \"\(shown(word))\""))
        }
        return node
    }

    private mutating func readValue(into property: inout EditableDeviceTree.Property) throws {
        try skipSpace()
        if take("placeholder") {
            property.isPlaceholder = true
            try expect("(")
            try skipSpace()
            property.bytes = try string()
            try readLength(for: &property.bytes, mayDropNUL: true)
            guard !property.bytes.isEmpty else { throw error("a placeholder cannot be empty") }
            try expect(")")
            return
        }
        repeat {
            try skipSpace()
            switch current {
            case UInt8(ascii: "\""):
                property.bytes += try string()
                if try readLength(for: &property.bytes, mayDropNUL: false) { return }
            case UInt8(ascii: "<"):
                try cells(into: &property.bytes)
            case UInt8(ascii: "["):
                try byteString(into: &property.bytes)
            default:
                throw error("syntax error: expected a value")
            }
        } while try accept(",")
    }

    /// Reads `/` and the length of the whole value, and fills the value with zeros up to it.
    @discardableResult
    private mutating func readLength(for bytes: inout [UInt8], mayDropNUL: Bool) throws -> Bool {
        guard try accept("/") else { return false }
        try skipSpace()
        let start = position
        let length = Int(try number())
        guard length <= DeviceTree.maximumValueLength else { throw error("the length is too large", at: start) }
        if length < bytes.count {
            guard mayDropNUL, length == bytes.count - 1 else {
                throw error("the length is less than that of the text", at: start)
            }
            bytes.removeLast()
            return true
        }
        let fill = length - bytes.count
        guard fill <= fillLeft else {
            throw error("lengths add too many zeros in all (--max-fill sets the limit)", at: start)
        }
        fillLeft -= fill
        bytes.append(contentsOf: repeatElement(0, count: fill))
        return true
    }

    // MARK: Values

    /// Reads a string in quotes and adds its NUL.
    private mutating func string() throws -> [UInt8] {
        let start = position
        guard take("\"") else { throw error("syntax error: expected a string") }
        var bytes: [UInt8] = []
        while let byte = current {
            let position = position
            advance()
            switch byte {
            case UInt8(ascii: "\""):
                bytes.append(0)
                return bytes
            case UInt8(ascii: "\\"):
                switch current {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"): bytes.append(current!)
                case UInt8(ascii: "n"): bytes.append(UInt8(ascii: "\n"))
                case UInt8(ascii: "t"): bytes.append(UInt8(ascii: "\t"))
                default:
                    throw error("only \\\", \\\\, \\n and \\t are known after a backslash", at: position)
                }
                advance()
            case 0:
                throw error("a string contains a NUL", at: position)
            default:
                bytes.append(byte)
            }
        }
        throw error("the string has no end", at: start)
    }

    private mutating func cells(into bytes: inout [UInt8]) throws {
        try expect("<")
        while try !accept(">") {
            let cell = try number()
            for shift in stride(from: 0, to: 32, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: cell >> shift))
            }
        }
    }

    /// Reads a decimal or hexadecimal number.
    private mutating func number() throws -> UInt32 {
        let start = position
        let digits = word(where: isNameCharacter)
        guard !digits.isEmpty else { throw error("syntax error: expected a number") }
        let value: UInt64?
        if digits.contains("+") || digits.contains("-") {
            value = nil
        } else if digits.hasPrefix("0x") || digits.hasPrefix("0X") {
            value = UInt64(digits.dropFirst(2), radix: 16)
        } else if digits.count > 1, digits.hasPrefix("0") {
            throw error("octal numbers are not supported", at: start)
        } else {
            value = UInt64(digits)
        }
        guard let value else { throw error("\"\(shown(digits))\" is not a number", at: start) }
        guard let cell = UInt32(exactly: value) else {
            throw error("\"\(shown(digits))\" does not fit into 32 bits", at: start)
        }
        return cell
    }

    /// Reads bytes as pairs of hexadecimal digits, with or without space between the pairs.
    private mutating func byteString(into bytes: inout [UInt8]) throws {
        try expect("[")
        while try !accept("]") {
            guard let high = hexDigit() else { throw error("syntax error: expected two hexadecimal digits") }
            guard let low = hexDigit() else { throw error("syntax error: expected a second hexadecimal digit") }
            bytes.append(high << 4 | low)
        }
    }

    private mutating func hexDigit() -> UInt8? {
        guard let byte = current, byte < 0x80,
            let digit = Character(UnicodeScalar(byte)).hexDigitValue
        else { return nil }
        advance()
        return UInt8(digit)
    }

    // MARK: Characters

    private struct Position {
        var source: String
        var line: Int
        var column: Int
    }

    private var current: UInt8? {
        source.offset < source.bytes.count ? source.bytes[source.offset] : nil
    }

    private var position: Position {
        Position(source: source.name, line: source.line, column: source.offset - source.lineStart + 1)
    }

    private mutating func advance() {
        let isNewline = source.bytes[source.offset] == UInt8(ascii: "\n")
        source.offset += 1
        if isNewline {
            source.line += 1
            source.lineStart = source.offset
        }
    }

    private func location(_ position: Position) -> String {
        "\(shown(position.source)):\(position.line).\(position.column)"
    }

    private func error(_ message: String, at place: Position? = nil) -> SourceError {
        SourceError(location: location(place ?? position), message: message)
    }

    /// Takes the text, which has no newline, if it comes next. Does not skip space.
    private mutating func take(_ text: String) -> Bool {
        guard source.bytes[source.offset...].starts(with: text.utf8) else { return false }
        source.offset += text.utf8.count
        return true
    }

    private mutating func accept(_ character: String) throws -> Bool {
        try skipSpace()
        return take(character)
    }

    private mutating func expect(_ character: String) throws {
        guard try accept(character) else { throw error("syntax error: expected \"\(character)\"") }
    }

    private mutating func word(where condition: (UInt8) -> Bool) -> String {
        let bytes = source.bytes[source.offset...].prefix(while: condition)
        source.offset += bytes.count
        return String(decoding: bytes, as: UTF8.self)
    }

    private mutating func name(or expected: String) throws -> String {
        try skipSpace()
        let name = word(where: isNameCharacter)
        guard !name.isEmpty else { throw error("syntax error: expected \(expected)") }
        return name
    }

    /// Skips space and comments, enters included files, and leaves them at their end.
    private mutating func skipSpace() throws {
        while true {
            guard let byte = current else {
                guard let next = including.popLast() else { return }
                source = next
                continue
            }
            if [0x20, 0x09, 0x0a, 0x0b, 0x0c, 0x0d].contains(byte) {
                advance()
            } else if byte != UInt8(ascii: "/") {
                return
            } else if take("//") {
                while let byte = current, byte != UInt8(ascii: "\n") { advance() }
            } else if take("/*") {
                var start = position
                start.column -= 2
                while !take("*/") {
                    guard current != nil else { throw error("the comment has no end", at: start) }
                    advance()
                }
            } else if take("/include/") {
                try include()
            } else {
                return
            }
        }
    }

    private mutating func include() throws {
        while let byte = current, byte == 0x20 || byte == 0x09 { advance() }
        let start = position
        let name = String(decoding: try string().dropLast(), as: UTF8.self)
        guard including.count < Self.maximumIncludeDepth else {
            throw error("Includes nested too deeply", at: start)
        }
        let file: (name: String, bytes: [UInt8])
        do {
            file = try load(name, source.name, textLeft)
        } catch {
            throw self.error(error.message, at: start)
        }
        guard file.bytes.count <= textLeft else {
            throw error("the included files are too large in all", at: start)
        }
        textLeft -= file.bytes.count
        including.append(source)
        source = Source(name: file.name, bytes: file.bytes)
    }
}
