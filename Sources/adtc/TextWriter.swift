// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import DeviceTreeKit

/// The characters that the source text allows in names.
func isNameCharacter(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
        UInt8(ascii: "a")...UInt8(ascii: "z"): true
    default: "-_.,#@+:".utf8.contains(byte)
    }
}

private func isPrintable(_ byte: UInt8) -> Bool {
    (0x20...0x7e).contains(byte)
}

/// The word before a node's `{`. It is for the reader only; the `name` property is what counts.
func headingWord(for node: EditableDeviceTree.Node) -> String {
    let name = (node["name"]?.bytes ?? []).prefix { $0 != 0 }
    return name.isEmpty ? "unknown" : spelled(name)
}

private func spelled(_ name: some Sequence<UInt8>) -> String {
    String(decoding: name.map { isNameCharacter($0) ? $0 : UInt8(ascii: "_") }, as: UTF8.self)
}

/// Writes a tree as source text.
struct TextWriter {
    /// The text so far.
    private(set) var text = "/dts-v1/;\n\n"

    /// What the text does not hold, each with its place in the tree.
    private(set) var losses = MessageList()

    private var path = NodePath()

    init(_ tree: EditableDeviceTree) {
        write(tree.root, depth: 0)
    }

    private mutating func write(_ node: EditableDeviceTree.Node, depth: Int) {
        let indent = String(repeating: "    ", count: depth)
        text += "\(indent)\(headingWord(for: node)) {\n"
        for property in node.properties {
            write(property, indent: indent + "    ")
        }
        if !node.properties.isEmpty, !node.children.isEmpty {
            text += "\n"
        }
        for child in node.children {
            path.enter(child.displayName)
            write(child, depth: depth + 1)
            path.leave()
        }
        text += "\(indent)};\n"
    }

    private mutating func write(_ property: EditableDeviceTree.Property, indent: String) {
        let path = path
        var name = spelled(property.name.utf8)
        if name.isEmpty { name = "_" }
        if name != property.name {
            losses.add("\(path.property(property.name)): the property's name is written as \"\(name)\"")
        }
        text += indent + name
        if property.bytes.isEmpty {
            if property.isPlaceholder {
                losses.add("\(path.property(property.name)): the placeholder flag of an empty value is lost")
            }
        } else {
            text += " = "
            text += property.isPlaceholder
                ? placeholder(property)
                : value(property.bytes, mayBeText: property.name != "reg")
        }
        text += ";\n"
    }

    private mutating func placeholder(_ property: EditableDeviceTree.Property) -> String {
        let bytes = property.bytes
        let path = path
        let content = bytes.prefix { $0 != 0 }
        if bytes[content.count...].contains(where: { $0 != 0 }) {
            losses.add("\(path.property(property.name)): the bytes after the placeholder's text are lost")
        }
        var known = Array(content)
        for index in known.indices where !isPrintable(known[index]) {
            if known[index] != UInt8(ascii: "\n"), known[index] != UInt8(ascii: "\t") {
                known[index] = UInt8(ascii: "?")
            }
        }
        if known[...] != content {
            losses.add("\(path.property(property.name)): characters of the placeholder's text are written as \"?\"")
        }
        let length = bytes.count == content.count + 1 ? "" : "/\(bytes.count)"
        return "placeholder(\(quoted(known[...]))\(length))"
    }

    private func value(_ bytes: [UInt8], mayBeText: Bool) -> String {
        if mayBeText, let strings = strings(bytes) { return strings }
        if bytes.count.isMultiple(of: 4) {
            let cells = stride(from: 0, to: bytes.count, by: 4).map { start in
                let cell = bytes[start..<start + 4].reversed().reduce(0 as UInt32) { $0 << 8 | UInt32($1) }
                return "0x" + String(cell, radix: 16)
            }
            return "<" + cells.joined(separator: " ") + ">"
        }
        let digits = bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }
        return "[" + digits.joined(separator: " ") + "]"
    }

    /// The value as strings, if it is printable strings followed by nothing but zeros.
    ///
    /// A single string of one character is left out, since small numbers look the same.
    private func strings(_ bytes: [UInt8]) -> String? {
        guard let last = bytes.lastIndex(where: { $0 != 0 }), last + 1 < bytes.count else { return nil }
        let parts = bytes[...last].split(separator: 0, omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isPrintable) }) else { return nil }
        guard parts.count > 1 || parts[0].count > 1 else { return nil }
        let length = bytes.count == last + 2 ? "" : "/\(bytes.count)"
        return parts.map(quoted).joined(separator: ", ") + length
    }

    private func quoted(_ content: ArraySlice<UInt8>) -> String {
        var result: [UInt8] = [UInt8(ascii: "\"")]
        for byte in content {
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): result += [UInt8(ascii: "\\"), byte]
            case UInt8(ascii: "\n"): result += Array("\\n".utf8)
            case UInt8(ascii: "\t"): result += Array("\\t".utf8)
            default: result.append(byte)
            }
        }
        result.append(UInt8(ascii: "\""))
        return String(decoding: result, as: UTF8.self)
    }
}
