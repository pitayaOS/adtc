// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import DeviceTreeKit
import Foundation
import Testing
import os

@testable import adtc

typealias Node = EditableDeviceTree.Node
typealias Property = EditableDeviceTree.Property

func read(_ text: String, files: [String: String] = [:], maximumFill: Int = 1 << 20) throws -> EditableDeviceTree {
    var reader = reader(text, files: files, maximumFill: maximumFill)
    return try reader.readTree()
}

func reader(
    _ text: String, files: [String: String] = [:], maximumFill: Int = 1 << 20,
    maximumTextSize: Int = 1 << 20
) -> TextReader {
    TextReader(
        name: "a.dts", bytes: Array(text.utf8), maximumFill: maximumFill, maximumTextSize: maximumTextSize
    ) { name, _, _ throws(FileError) in
        guard let text = files[name] else { throw FileError(message: "no \(name)") }
        return (name, Array(text.utf8))
    }
}

/// The message of the error in a text, or `nil` if it can be read.
func message(_ text: String, files: [String: String] = [:], maximumTextSize: Int = 1 << 20) -> String? {
    var reader = reader(text, files: files, maximumTextSize: maximumTextSize)
    do {
        _ = try reader.readTree()
        return nil
    } catch let error as SourceError {
        return error.message
    } catch {
        return "unexpected: \(error)"
    }
}

/// Runs the function on a thread with as much stack as a program's main thread has.
///
/// Tests run on threads with little stack, which is not enough for the deepest trees in a build with
/// the address sanitizer.
func withMainThreadStack<Result: Sendable>(_ body: @escaping @Sendable () -> Result) -> Result {
    let result = OSAllocatedUnfairLock<Result?>(initialState: nil)
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        let value = body()
        result.withLock { $0 = value }
        done.signal()
    }
    thread.stackSize = 8 << 20
    thread.start()
    done.wait()
    return result.withLock { $0! }
}

/// The error for a value, which starts at line 1, column 17.
func valueError(_ value: String) -> String? {
    do {
        _ = try read("/dts-v1/; r { a = \(value); };")
        return nil
    } catch {
        return (error as? SourceError).map { "\($0.location) \($0.message)" } ?? "unexpected: \(error)"
    }
}

/// The text of one property's value.
func text(of bytes: [UInt8], name: String = "a", isPlaceholder: Bool = false) -> String {
    let property = Property(name: name, bytes: bytes, isPlaceholder: isPlaceholder)
    let writer = TextWriter(EditableDeviceTree(root: Node(properties: [property])))
    let line = writer.text.split(separator: "\n")[2]
    return line.trimmingPrefix(while: { $0 == " " }).dropFirst(name.count + 3).dropLast().description
}

extension Substring {
    func trimmingPrefix(while condition: (Character) -> Bool) -> Substring { drop(while: condition) }
}

let sampleText = """
    /dts-v1/;

    device-tree {
        compatible = "Example1,1", "Example";
        name = "device-tree";
        #address-cells = <0x2>;
        serial-number = placeholder("syscfg/Test"/24);
        model = "ABC"/32;
        mac = [00 11 22 33 44 55];
        quoted = "a \\"b\\" \\\\";
        empty;

        chosen {
            name = "chosen";
        };
        unknown {
            reg = <0x10000 0xffffffff>;

            cpu0 {
                name = "cpu0";
            };
            unknown {
            };
        };
    };

    """

@Suite struct Writing {
    @Test func layout() throws {
        let writer = TextWriter(try read(sampleText))
        #expect(writer.text == sampleText)
        #expect(writer.losses.count == 0)
    }

    @Test func kindsOfValues() {
        #expect(text(of: Array("ab\0".utf8)) == #""ab""#)
        #expect(text(of: Array("ab\0c\0".utf8)) == #""ab", "c""#)
        #expect(text(of: Array("ab\0c\0\0\0".utf8)) == #""ab", "c"/7"#)
        #expect(text(of: Array("a\0".utf8)) == "[61 00]")
        #expect(text(of: Array("a\0\0\0".utf8)) == "<0x61>")
        #expect(text(of: Array("ab".utf8)) == "[61 62]")
        #expect(text(of: Array("ab\0\0cd\0".utf8)) == "[61 62 00 00 63 64 00]")
        #expect(text(of: Array("\0ab\0".utf8)) == "<0x626100>")
        #expect(text(of: Array("abc\0".utf8), name: "reg") == "<0x636261>")
        #expect(text(of: [0x7f, 0x41, 0]) == "[7f 41 00]")
        #expect(text(of: [0, 0, 0, 0, 1, 0, 0, 0]) == "<0x0 0x1>")
        #expect(text(of: Array("ab\0".utf8), isPlaceholder: true) == #"placeholder("ab")"#)
        #expect(text(of: Array("ab".utf8), isPlaceholder: true) == #"placeholder("ab"/2)"#)
        #expect(text(of: [0], isPlaceholder: true) == #"placeholder("")"#)
    }

    @Test func losses() {
        let writer = TextWriter(EditableDeviceTree(root: Node(name: "r", children: [Node(name: "n", properties: [
            Property(name: "odd name", bytes: [1]),
            Property(name: "", bytes: [1]),
            Property(name: "a", isPlaceholder: true),
            Property(name: "b", bytes: [0x41, 0, 1], isPlaceholder: true),
            Property(name: "c", bytes: [0x41, 1, 0], isPlaceholder: true),
        ])])))
        #expect(writer.losses.count == 5)
        #expect(writer.losses.kept.allSatisfy { $0.hasPrefix("/n:") })
        #expect(writer.text.contains("odd_name = [01];"))
    }

    /// Whatever a tree holds, its text is readable, and gives the tree back unless a loss was told.
    @Test func randomTrees() throws {
        var random = SplitMix(state: 1)
        let bytes: [UInt8] = [0, 0, 0, 0x22, 0x5c, 0x0a, 0x20, 0x41, 0x42, 0x7e, 0x7f, 0xff]
        let names = ["name", "reg", "a", "placeholder", "#x-y_z.,@+:0", "0", "odd name", ""]
        func node(_ depth: Int) -> Node {
            Node(
                properties: (0..<Int.random(in: 0...4, using: &random)).map { _ in
                    Property(
                        name: names.randomElement(using: &random)!,
                        bytes: (0..<Int.random(in: 0...9, using: &random)).map { _ in
                            bytes.randomElement(using: &random)!
                        },
                        isPlaceholder: Int.random(in: 0...4, using: &random) == 0)
                },
                children: depth == 3 ? [] : (0..<Int.random(in: 0...2, using: &random)).map { _ in node(depth + 1) })
        }
        for _ in 0..<2000 {
            let tree = EditableDeviceTree(root: node(0))
            let writer = TextWriter(tree)
            let back = try read(writer.text)
            #expect((back == tree) == (writer.losses.count == 0), "\(writer.text)")
        }
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ z >> 30) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ z >> 27) &* 0x94d0_49bb_1331_11eb
        return z ^ z >> 31
    }
}

@Suite struct Reading {
    @Test func freeForm() throws {
        let tree = try read("""
            // comment
            /dts-v1/ ; /* another
            */ / { a=<1 0x2/**/3>;b = [0102 03], "x" , <> ; c = "l\\n\\t"; name="r";n{name="n";} ; };
            """)
        #expect(tree.root["a"]?.integers(as: UInt32.self) == [1, 2, 3])
        #expect(tree.root["b"]?.bytes == [1, 2, 3, 0x78, 0])
        #expect(tree.root["c"]?.string == "l\n\t")
        #expect(tree.root.children.map(\.name) == ["n"])
    }

    @Test func headingIsNotStored() throws {
        var reader = reader("/dts-v1/;\nr {\n  x { name = \"y\"; };\n  z { };\n name { name = \"name\"; }; };")
        let tree = try reader.readTree()
        #expect(tree.root.children.map(\.name) == ["y", nil, "name"])
        #expect(reader.findings.kept[.nameProperties]?.map(\.location) == ["a.dts:3.3"])
        #expect(reader.findings.counts == [.nameProperties: 1])
    }

    @Test func errors() {
        #expect(valueError("<1>") == nil)
        #expect(valueError("<010>") == "a.dts:1.20 octal numbers are not supported")
        #expect(valueError("<0x100000000>") == "a.dts:1.20 \"0x100000000\" does not fit into 32 bits")
        #expect(valueError(#""a\x41""#) == "a.dts:1.21 only \\\", \\\\, \\n and \\t are known after a backslash")
        #expect(valueError(#""ab"/2"#) == "a.dts:1.24 the length is less than that of the text")
        #expect(valueError(#"placeholder("ab"/2)"#) == nil)
        #expect(valueError(#"placeholder("ab"/1)"#) != nil)
        #expect(valueError(#"placeholder(""/0)"#) != nil)
        #expect(valueError(#""ab"/8, "c""#) != nil)
        #expect(valueError(#""ab"/2000000"#)?.contains("--max-fill") == true)
        #expect(valueError(#""ab"/4294967295"#) == "a.dts:1.24 the length is too large")
        for value in ["", "<1", "<-1>", "<+1>", "<0x>", "<0x-1>", "<99999999999999999999>", "[1]", "[0 3]", "[1 g]", "\"a", "x", "<1>,", "<1> <2>", "\"a\0b\""] {
            #expect(valueError(value) != nil, "\(value)")
        }
        for text in [
            "", "r { };", "/dts-v1/;", "/dts-v1/; r { }", "/dts-v1/; r { }; s { };", "/dts-v1/; r { a };",
            "/dts-v1/; r { a { }; b; };", "/dts-v1/; r { a b; };", "/dts-v1/; /* r { };", "/dts-v1/ r { };",
            "/dts-v1/; r { \(String(repeating: "x", count: 32)); };", "/dts-v1/; /memreserve/ 1 2; r { };",
        ] {
            #expect(throws: SourceError.self, "\(text)") { try read(text) }
        }
    }

    @Test func fillLimit() {
        #expect(throws: Never.self) {
            try read("/dts-v1/; r { a = \"b\"/52; b = \"b\"/52; };", maximumFill: 100)
        }
        let error = #expect(throws: SourceError.self) {
            try read("/dts-v1/; r { a = \"b\"/52; b = \"b\"/53; };", maximumFill: 100)
        }
        #expect(error?.message.contains("--max-fill") == true)
    }

    @Test func depthLimit() {
        let messages = withMainThreadStack {
            [128, 129, 100_000].map { levels in
                message("/dts-v1/; " + String(repeating: "n { ", count: levels + 1)
                    + String(repeating: "}; ", count: levels + 1))
            }
        }
        let refusal = "nodes are nested deeper than 128 levels"
        #expect(messages == [nil, refusal, refusal])
    }

    @Test func includeLimits() {
        func chain(_ count: Int) -> [String: String] {
            Dictionary(uniqueKeysWithValues: (1...count).map {
                ("\($0)", $0 == count ? "a;" : "/include/ \"\($0 + 1)\"")
            })
        }
        let text = "/dts-v1/; r { /include/ \"1\" };"
        #expect(message(text, files: chain(100)) == nil)
        #expect(message(text, files: chain(101)) == "Includes nested too deeply")
        #expect(message(text, files: ["1": "/include/ \"1\""]) == "Includes nested too deeply")

        let twice = "/dts-v1/; r { /include/ \"1\" /include/ \"1\" };"
        #expect(message(twice, files: ["1": "ab;"], maximumTextSize: 6) == nil)
        #expect(message(twice, files: ["1": "ab;"], maximumTextSize: 5) == "the included files are too large in all")
        #expect(message(text) == "no 1")
    }

    /// Names of any length and kind give short messages, and only so many of them.
    @Test func messagesAreLimited() {
        let name = String(repeating: "x", count: 10_000)
        let children = String(repeating: "c { };", count: 1_000)
        var reader = reader("/dts-v1/; r { name = \"root\"; \(name) { name = \"\(name)\"; \(children) }; };")
        var findings = Findings()
        try! reader.readTree().check(&findings)
        #expect(findings.counts == [.nameProperties: 1_000])
        #expect(findings.kept[.nameProperties]?.count == 100)
        #expect(findings.kept[.nameProperties]?.allSatisfy { $0.message.count < 200 } == true)

        #expect(shown("a\u{1b}[31m\u{202e}\n\u{9b}é") == "a.[31m...é")
        #expect(shown(String(repeating: "x", count: 64)) == String(repeating: "x", count: 64))
        #expect(shown(String(repeating: "x", count: 65)) == String(repeating: "x", count: 64) + "...")
        #expect(valueError("<\(name)>")!.count < 200)

        let node = Node(properties: (0..<150).map { _ in Property(name: "a\u{1b}[31mb", bytes: [1]) })
        let losses = TextWriter(EditableDeviceTree(root: node)).losses
        #expect(losses.count == 150 && losses.lines.count == 101 && losses.lines.last == "and 50 more")
        #expect(losses.lines.allSatisfy { !$0.contains("\u{1b}") })
    }

    @Test func includes() throws {
        let files = ["props": "b; /include/ \"more\" d;", "more": "c;"]
        let tree = try read("/dts-v1/; r { a; /include/ \"props\" e; };", files: files)
        #expect(tree.root.properties.map(\.name) == ["a", "b", "c", "d", "e"])
        #expect(throws: SourceError(location: "bad:2.2", message: "syntax error: expected a value")) {
            try read("/dts-v1/; r {\n/include/ \"bad\"\n};", files: ["bad": "a =\n ;"])
        }
    }

    /// No cut or changed text makes the reader trap.
    @Test func damagedText() {
        let text = Array(sampleText.utf8)
        for index in text.indices {
            for change: [UInt8] in [[], [0], [0x22], [0x2f], [0x7b], [0x7d], [0xff]] {
                let bytes = Array(text[..<index]) + change + text[(index + (change.isEmpty ? 0 : 1))...]
                for input in [bytes, Array(bytes[..<index]) + change] {
                    var reader = TextReader(name: "a", bytes: input) { _, _, _ throws(FileError) in throw FileError(message: "") }
                    _ = try? reader.readTree()
                }
            }
        }
    }
}
