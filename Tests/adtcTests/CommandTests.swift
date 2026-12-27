// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Compression
import DeviceTreeKit
import Foundation
import Testing

@testable import adtc

private func options(_ arguments: String...) throws -> Options {
    guard case .convert(let options) = try Command(arguments: arguments) else {
        throw OptionError.fatal("no conversion")
    }
    return options
}

@Suite struct CommandLineForms {
    @Test func forms() throws {
        for arguments in [
            ["-I", "adt", "-qq", "-s", "x"], ["-Iadt", "-qqs", "x"], ["x", "-qsqIadt"],
            ["--in-format=adt", "--quiet", "--quiet", "--sort", "--", "x"],
            ["--in-f", "adt", "-q", "-q", "--so", "x"],
        ] {
            guard case .convert(let options) = try Command(arguments: arguments) else {
                Issue.record("no conversion")
                continue
            }
            #expect(options.inputFormat == .adt && options.quiet == 2 && options.sort && options.input == "x")
        }
        #expect(try options().input == "-")
        #expect(try options("-").input == "-")
        #expect(try options("--", "-x").input == "-x")
        #expect(try options("-S", "0x20").minimumSize == 32)
        #expect(try options("-p010").padding == 8)
        #expect(try options("-W", "no-name_properties").checks.warnings.contains(.nameProperties) == false)
        #expect(try Command(arguments: ["-h"]) == .help)
        #expect(try Command(arguments: ["--version"]) == .version)
    }

    @Test func mistakes() {
        for arguments in [["-Z"], ["--bogus"], ["--out"  + "x"], ["-I"], ["a", "b"], ["--sort=1"], ["--in"]] {
            #expect(throws: OptionError.self, "\(arguments)") { try Command(arguments: arguments) }
        }
        for arguments in [["-a3"], ["-a0"], ["-Szz"], ["-p-1"], ["-p1", "-S1"], ["-Wfoo"], ["-Ifoo"], ["-Oim4p"]] {
            let error = #expect(throws: OptionError.self, "\(arguments)") { try Command(arguments: arguments) }
            if case .usage = error { Issue.record("\(arguments)") }
        }
    }

    @Test func refusedOptionsSayWhy() {
        for arguments in [["-V17"], ["-R", "1"], ["-b0"], ["-Hboth"], ["-@"], ["-L"], ["-A"], ["-T"],
            ["-Idtb"], ["-Ifs"], ["-Oyaml"], ["-Oasm"], ["--symbols"]]
        {
            let error = #expect(throws: OptionError.self) { try Command(arguments: arguments) }
            guard case .fatal(let message) = error else {
                Issue.record("\(arguments)")
                continue
            }
            #expect(message.contains("is not available: "))
        }
    }
}

/// Runs conversions on files in memory.
private final class Run {
    var files: [String: [UInt8]] = [:]
    var messages: [String] = []

    func callAsFunction(_ arguments: String...) throws {
        guard case .convert(let options) = try Command(arguments: arguments) else { return }
        try Conversion(
            options: options,
            read: { self.files[$0] ?? [] },
            write: { self.files[$0] = $1 },
            report: { self.messages.append($0) }
        ).run()
    }
}

@Suite struct Conversions {
    private let run = Run()

    init() throws {
        run.files["t.dts"] = Array(sampleText.utf8)
        try run("-q", "t.dts", "-o", "t.adt")
    }

    @Test func thereAndBack() throws {
        try run("t.adt", "-q")
        #expect(run.files["-"] == Array(sampleText.utf8))
        #expect(run.messages.isEmpty)
    }

    @Test func formatIsGuessed() throws {
        #expect(try Conversion.guessFormat(run.files["t.adt"]!) == .adt)
        #expect(try Conversion.guessFormat(run.files["t.dts"]!) == .dts)
        #expect(try Conversion.guessFormat(payload([1, 2])) == .im4p)
        #expect(try Conversion.guessFormat([]) == .dts)
        #expect(throws: Failure.self) { try Conversion.guessFormat([0xd0, 0x0d, 0xfe, 0xed, 0, 0]) }
    }

    @Test func sizes() throws {
        let size = run.files["t.adt"]!.count
        try run("-q", "-p", "5", "-a", "16", "t.adt", "-Oadt", "-o", "x")
        #expect(run.files["x"]!.count == (size + 5 + 15) / 16 * 16)
        #expect(run.files["x"]!.starts(with: run.files["t.adt"]!))
        try run("-q", "-S4096", "t.adt", "-Oadt", "-o", "x")
        #expect(run.files["x"]!.count == 4096)
        run.messages = []
        try run("-Wno-name_properties", "x", "-o", "y")
        #expect(run.messages == ["Warning: x: offset 0x\(String(size, radix: 16)): \(4096 - size) more bytes after the tree; not kept"])
        #expect(run.files["y"] == Array(sampleText.utf8))
    }

    @Test func checksAndForce() throws {
        run.files["d.dts"] = Array("/dts-v1/; r { name = \"r\"; a; a; };".utf8)
        try run("d.dts", "-o", "ok")
        #expect(run.messages == ["d.dts: Warning (duplicate_property_names): /:a: Duplicate property name"])
        run.messages = []
        #expect(throws: Failure(message: "", exitCode: 2)) {
            try run("d.dts", "-Eduplicate_property_names", "-o", "no")
        }
        #expect(run.files["no"] == nil)
        #expect(run.messages.count == 2)
        try run("d.dts", "-f", "-Eduplicate_property_names", "-o", "forced")
        #expect(run.files["forced"] == run.files["ok"])
    }

    /// An error counts even if its message is not among those that are kept.
    @Test func manyFindings() throws {
        let properties = String(repeating: "a;", count: 151)
        run.files["m.dts"] = Array("/dts-v1/; r { name = \"root\"; \(properties) };".utf8)
        try run("-Wno-name_properties", "m.dts", "-o", "m")
        #expect(run.messages.count == 101)
        #expect(run.messages.last == "m.dts: Warning (duplicate_property_names): and 50 more")
        run.messages = []
        #expect(throws: Failure(message: "", exitCode: 2)) {
            try run("-qq", "-Eduplicate_property_names", "m.dts", "-o", "n")
        }
        #expect(run.messages == ["ERROR: Input tree has errors, aborting (use -f to force output)"])
    }

    @Test func bytesAfterThePayload() throws {
        run.files["p"] = payload(run.files["t.adt"]!, type: "a\u{1b}bc") + [0]
        try run("-Wno-name_properties", "p", "-o", "q")
        #expect(run.messages == [
            "Warning: p: the payload's type is \"a.bc\", not that of a device tree",
            "Warning: p: bytes after the image4 payload; not kept",
        ])
        #expect(run.files["q"] == Array(sampleText.utf8))
    }

    @Test func sorting() throws {
        run.files["s.dts"] = Array("""
            /dts-v1/; r { b; name = "root"; a; ny { name = "ny"; }; nx { name = "nx"; }; };
            """.utf8)
        try run("-q", "-s", "-Odts", "s.dts")
        #expect(run.files["-"] == Array("""
            /dts-v1/;

            root {
                a;
                b;
                name = "root";

                nx {
                    name = "nx";
                };
                ny {
                    name = "ny";
                };
            };

            """.utf8))
    }

    @Test func dependencies() throws {
        try run("-q", "t.dts", "-o", "my out", "-d", "dep")
        #expect(run.files["dep"] == Array("my\\ out: t.dts\n".utf8))
    }

    @Test func sourceErrors() {
        run.files["e.dts"] = Array("/dts-v1/;\nr { a = };".utf8)
        #expect(throws: Failure(message: "Unable to parse input tree")) { try run("-qqq", "e.dts") }
        #expect(run.messages == ["Error: e.dts:2.9: syntax error: expected a value"])
    }
}

/// Runs the built program itself.
@Suite struct Program {
    private struct Result {
        var exitCode: Int32
        var output: [UInt8]
        var messages: String
    }

    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "adtc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(sampleText.utf8).write(to: directory.appending(path: "t.dts"))
    }

    private func run(_ arguments: String..., input: [UInt8] = []) throws -> Result {
        let process = Process()
        process.executableURL = Bundle(for: Run.self).bundleURL
            .deletingLastPathComponent().appending(path: "adtc")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Files instead of pipes: they cannot fill up, whatever the program does.
        let id = UUID().uuidString
        let urls = ["in", "out", "err"].map { directory.appending(path: "\($0)-\(id)") }
        try Data(input).write(to: urls[0])
        try Data().write(to: urls[1])
        try Data().write(to: urls[2])
        process.standardInput = try FileHandle(forReadingFrom: urls[0])
        process.standardOutput = try FileHandle(forWritingTo: urls[1])
        process.standardError = try FileHandle(forWritingTo: urls[2])
        try process.run()
        process.waitUntilExit()
        return Result(
            exitCode: process.terminationReason == .exit ? process.terminationStatus : -1,
            output: [UInt8](try Data(contentsOf: urls[1])),
            messages: String(decoding: try Data(contentsOf: urls[2]), as: UTF8.self))
    }

    @Test func throughStandardInputAndOutput() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = try run("-q", input: Array(sampleText.utf8))
        #expect(binary.exitCode == 0 && binary.messages.isEmpty)
        let text = try run("-q", "-", input: binary.output)
        #expect(text.exitCode == 0 && text.messages.isEmpty)
        #expect(text.output == Array(sampleText.utf8))
    }

    @Test func throughFiles() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try run("-q", "t.dts", "-o", "t.adt").exitCode == 0)
        try Data(payload([UInt8](Data(contentsOf: directory.appending(path: "t.adt")))))
            .write(to: directory.appending(path: "t.im4p"))
        #expect(try run("-q", "t.im4p").output == Array(sampleText.utf8))
        // A file can be its own output.
        #expect(try run("-q", "t.adt", "-o", "t.adt").exitCode == 0)
        #expect(try Data(contentsOf: directory.appending(path: "t.adt")) == Data(sampleText.utf8))
    }

    @Test func exitCodes() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let help = try run("-h")
        #expect(help.exitCode == 0 && help.output.starts(with: "Usage: adtc".utf8) && help.messages.isEmpty)
        let version = try run("-v")
        #expect(version.exitCode == 0 && version.output.starts(with: "Version: ".utf8))
        let unknown = try run("-Z")
        #expect(unknown.exitCode == 1 && unknown.output.isEmpty)
        #expect(unknown.messages.hasPrefix("Usage: ") && unknown.messages.hasSuffix("\nError: unknown option -Z\n"))
        let missing = try run("none.dts")
        #expect(missing.exitCode == 1)
        #expect(missing.messages == "FATAL ERROR: Couldn't open \"none.dts\": No such file or directory\n")
        let refused = try run("-V", "17", "t.dts")
        #expect(refused.exitCode == 1 && refused.output.isEmpty)
        #expect(refused.messages == "FATAL ERROR: Option -V is not available: the binary format has no version number\n")
        let empty = try run()
        #expect(empty.exitCode == 1)
        #expect(empty.messages.hasPrefix("Error: <stdin>:1.1: syntax error"))
        #expect(empty.messages.hasSuffix("\nFATAL ERROR: Unable to parse input tree\n"))
        let checked = try run("-Ename_properties", "t.dts")
        #expect(checked.exitCode == 2 && checked.output.isEmpty)
        #expect(checked.messages.hasSuffix("ERROR: Input tree has errors, aborting (use -f to force output)\n"))
        let forced = try run("-Ename_properties", "-f", "t.dts")
        #expect(forced.exitCode == 0 && !forced.output.isEmpty)
        let damaged = try run("-Iadt", input: [1, 0, 0, 0, 0, 0, 0, 0])
        #expect(damaged.exitCode == 1 && damaged.messages.contains("offset 0x0: "))
        #expect(try run("t.dts", "-o", "none/x").exitCode == 1)
    }

    @Test func includeDirectories() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let below = directory.appending(path: "d")
        try FileManager.default.createDirectory(at: below, withIntermediateDirectories: true)
        try Data("a; /include/ \"b.dtsi\"".utf8).write(to: below.appending(path: "a.dtsi"))
        try Data("b;".utf8).write(to: below.appending(path: "b.dtsi"))
        try Data("/dts-v1/; r { name = \"root\"; /include/ \"a.dtsi\" };".utf8)
            .write(to: directory.appending(path: "i.dts"))
        let missing = try run("-q", "i.dts")
        #expect(missing.exitCode == 1)
        #expect(missing.messages.hasPrefix("Error: i.dts:1.40: Couldn't open \"a.dtsi\": No such file"))
        let found = try run("-q", "-i", "d", "-d", "dep", "-Odts", "i.dts")
        #expect(found.output == Array("/dts-v1/;\n\nroot {\n    name = \"root\";\n    a;\n    b;\n};\n".utf8))
        #expect(try String(contentsOf: directory.appending(path: "dep"), encoding: .utf8)
            == "-: i.dts d/a.dtsi d/b.dtsi\n")
    }

    @Test func includesWithoutEnd() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try readFile("/dev/zero", limit: 100_000).count <= 100_000 + 1 << 16)
        try Data("/dts-v1/; r { /include/ \"/dev/zero\" };".utf8).write(to: directory.appending(path: "z.dts"))
        let result = try run("z.dts")
        #expect(result.exitCode == 1 && result.messages.contains("the included files are too large in all"))
    }

    @Test func includeNamedLikeStandardInput() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("a;".utf8).write(to: directory.appending(path: "-"))
        try Data("/dts-v1/; r { /include/ \"-\" };".utf8).write(to: directory.appending(path: "i.dts"))
        let result = try run("-q", "-Odts", "i.dts", input: Array("wrong;".utf8))
        #expect(result.output == Array("/dts-v1/;\n\nunknown {\n    a;\n};\n".utf8))
    }
}

// MARK: Image4 payloads

private func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
    let count = content.count
    let length: [UInt8] = count < 0x80
        ? [UInt8(count)] : [0x83, UInt8(count >> 16), UInt8(count >> 8 & 0xff), UInt8(count & 0xff)]
    return [tag] + length + content
}

private func payload(_ data: [UInt8], type: String = "dtre", more: [UInt8] = []) -> [UInt8] {
    der(0x30, der(0x16, Array("IM4P".utf8)) + der(0x16, Array(type.utf8)) + der(0x16, Array("x".utf8))
        + der(0x04, data) + more)
}

/// A header and LZSS data that has the given items: a literal byte, or a window position and length.
private func lzss(_ items: [(UInt8?, position: Int, length: Int)], expanded: [UInt8]) -> [UInt8] {
    func field(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(value >> (24 - 8 * $0) & 0xff) } }
    var data: [UInt8] = []
    for start in stride(from: 0, to: items.count, by: 8) {
        let group = items[start..<min(start + 8, items.count)]
        data.append(group.enumerated().reduce(0) { $1.element.0 == nil ? $0 : $0 | 1 << $1.offset })
        for (literal, position, length) in group {
            data += literal.map { [$0] }
                ?? [UInt8(position & 0xff), UInt8(position >> 4 & 0xf0 | (length - 3))]
        }
    }
    var a = 1, b = 0
    for byte in expanded { a = (a + Int(byte)) % 65521; b = (b + a) % 65521 }
    let header = Array("complzss".utf8) + field(b << 16 | a) + field(expanded.count) + field(data.count)
    return header + Array(repeating: 0, count: 0x180 - header.count) + data
}

@Suite struct Image4Payloads {
    private let content: [UInt8] = Array(repeating: Array("device tree ".utf8), count: 500).flatMap { $0 }

    @Test func plain() throws {
        let result = try Image4Payload(payload(content))
        #expect(result.content == content && result.type == "dtre")
    }

    @Test func lzfse() throws {
        var data = [UInt8](repeating: 0, count: 10_000)
        let count = compression_encode_buffer(&data, data.count, content, content.count, nil, COMPRESSION_LZFSE)
        data = Array(data[..<count])
        let result = try Image4Payload(payload(data))
        #expect(result.content == content && result.leftovers.isEmpty)
        #expect(try Image4Payload(payload(data + [0])).leftovers == ["bytes after the LZFSE data"])
        #expect(throws: PayloadError.self) { try Image4Payload(payload(Array(data[..<4]))) }
    }

    /// Data that does not fit into the decoder's first buffer, up to the limit and beyond it.
    @Test func lzfseSizes() throws {
        for (size, isAccepted) in [(1 << 20, true), (64 << 20, true), (64 << 20 + 1, false)] {
            let zeros = [UInt8](repeating: 0, count: size)
            var data = [UInt8](repeating: 0, count: 1 << 20)
            let count = compression_encode_buffer(&data, data.count, zeros, size, nil, COMPRESSION_LZFSE)
            try #require(count > 0)
            let file = payload(Array(data[..<count]))
            if isAccepted {
                let same = try Image4Payload(file).content == zeros
                #expect(same)
            } else {
                #expect(throws: PayloadError("the data expands to more than 67108864 bytes")) {
                    try Image4Payload(file)
                }
            }
        }
    }

    /// The window wraps, and a match at the position written next means 4096 bytes back.
    @Test func lzssWindow() throws {
        let literals = (0..<5_000).map { UInt8(truncatingIfNeeded: $0 &* $0 >> 5) }
        let position = (4078 + literals.count) % 4096
        let expanded = literals + literals[(5_000 - 4_096)..<(5_000 - 4_096 + 18)]
        let data = lzss(literals.map { ($0, 0, 0) } + [(nil, position, 18)], expanded: expanded)
        #expect(try Image4Payload(payload(data)).content == expanded)
    }

    @Test func leftovers() throws {
        #expect(try Image4Payload(payload([1])).leftovers.isEmpty)
        #expect(try Image4Payload(payload([1]) + [0]).leftovers == ["bytes after the image4 payload"])
        let data = lzss([(0x61, 0, 0)], expanded: [0x61])
        #expect(try Image4Payload(payload(data)).leftovers.isEmpty)
        #expect(try Image4Payload(payload(data + [0])).leftovers == ["bytes after the LZSS data"])
    }

    @Test func lzssData() throws {
        // Two literals, a match that overlaps its own output, and one that reaches the initial spaces.
        let expanded = Array("abababab   ".utf8)
        let data = lzss([(0x61, 0, 0), (0x62, 0, 0), (nil, 4078, 6), (nil, 100, 3)], expanded: expanded)
        #expect(try Image4Payload(payload(data)).content == expanded)
        var damaged = data
        damaged[0x181] ^= 1
        #expect(throws: PayloadError.self) { try Image4Payload(payload(damaged)) }
        damaged = data
        damaged[12] = 0xff
        #expect(throws: PayloadError.self) { try Image4Payload(payload(damaged)) }
    }

    @Test func refused() {
        #expect(throws: PayloadError("the image4 payload is encrypted")) {
            try Image4Payload(payload(content, more: der(0x04, [1])))
        }
        let data = payload([1, 2, 3])
        for count in data.indices {
            #expect(throws: PayloadError.self) { try Image4Payload(Array(data[..<count])) }
        }
        for index in data.indices {
            for value: UInt8 in [0, 0x7f, 0x80, 0x84, 0xff] {
                var changed = data
                changed[index] = value
                _ = try? Image4Payload(changed)
            }
        }
    }
}

// MARK: Local files

/// Files outside the repository, named in `ADTC_TEST_FILES` with `:` between them.
///
/// Messages give only a file's position in the list and never its contents, which may be private.
private let localFiles = (ProcessInfo.processInfo.environment["ADTC_TEST_FILES"] ?? "")
    .split(separator: ":").map(String.init)

@Test(.enabled(if: !localFiles.isEmpty), arguments: localFiles.indices)
func localFileThroughText(index: Int) throws {
    let data = try readFile(localFiles[index])
    let writer = TextWriter(try EditableDeviceTree(parsing: data))
    let same = try read(writer.text).serialized() == data
    #expect(same && writer.losses.count == 0)
}
