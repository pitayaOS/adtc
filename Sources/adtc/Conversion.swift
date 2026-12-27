// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import DeviceTreeKit

/// An error that ends the program, with its exit code.
struct Failure: Error, Equatable {
    var message: String
    var exitCode: Int32 = 1
}

/// Runs one conversion. The file functions and the message function are given so that tests can
/// replace them.
struct Conversion {
    var options: Options
    var read: (String) throws -> [UInt8] = { try readFile($0) }
    var write: (String, [UInt8]) throws -> Void = { try writeFile($0, $1) }
    var report: (String) -> Void

    private var inputName: String { options.input == "-" ? "<stdin>" : options.input }

    func run() throws {
        let data = try read(options.input)
        let inputFormat = try options.inputFormat ?? Self.guessFormat(data)
        let outputFormat = options.outputFormat ?? (inputFormat == .dts ? .adt : .dts)

        var findings = Findings()
        var inputs = [options.input]
        var tree: EditableDeviceTree
        switch inputFormat {
        case .dts: (tree, findings) = try readText(data, inputs: &inputs)
        case .adt: tree = try readBinary(data)
        case .im4p: tree = try readPayload(data)
        }
        tree.check(&findings)

        // The dependencies are known now, and are of use even if the tree has errors.
        if let file = options.dependencyFile {
            let names = inputs.map(Self.escapedForMake).joined(separator: " ")
            try write(file, Array("\(Self.escapedForMake(options.output)): \(names)\n".utf8))
        }
        try judge(findings)
        if options.sort { tree = tree.sorted() }

        switch outputFormat {
        case .adt: try write(options.output, binary(of: tree))
        default: try write(options.output, text(of: tree))
        }
    }

    // MARK: Reading

    /// Tells the format from the content. Source text never has a NUL near its start, and a
    /// binary tree always does, in the high bytes of its first two counts.
    static func guessFormat(_ data: [UInt8]) throws(Failure) -> Format {
        if data.starts(with: [0xd0, 0x0d, 0xfe, 0xed]) {
            throw Failure(message: "The input is a flattened device tree (dtb), which adtc does not read")
        }
        if Image4Payload.matches(data) { return .im4p }
        return data.prefix(8).contains(0) ? .adt : .dts
    }

    private func readText(_ data: [UInt8], inputs: inout [String]) throws -> (EditableDeviceTree, Findings) {
        var included: [String] = []
        let paths = options.includePaths
        var reader = TextReader(name: inputName, bytes: data, maximumFill: options.maximumFill) {
            name, includedBy, limit throws(FileError) in
            let file = try loadInclude(name, includedBy: includedBy, paths: paths, limit: limit)
            included.append(file.name)
            return file
        }
        do {
            let tree = try reader.readTree()
            inputs += included
            return (tree, reader.findings)
        } catch let error as SourceError {
            report("Error: \(error.location): \(error.message)")
            throw Failure(message: "Unable to parse input tree")
        }
    }

    private func readBinary(_ data: [UInt8]) throws -> EditableDeviceTree {
        do {
            var dropped = MessageList()
            let tree = try EditableDeviceTree(parsing: data) { dropped.add("\($0); not kept") }
            warn(dropped)
            return tree
        } catch {
            throw Failure(message: "\(inputName): \(error)")
        }
    }

    private func readPayload(_ data: [UInt8]) throws -> EditableDeviceTree {
        do {
            let payload = try Image4Payload(data)
            // The second is the device tree of the restore system.
            if !["dtre", "rdtr"].contains(payload.type) {
                warn("\(inputName): the payload's type is \"\(shown(payload.type))\", not that of a device tree")
            }
            for leftover in payload.leftovers { warn("\(inputName): \(leftover); not kept") }
            return try readBinary(payload.content)
        } catch let error as PayloadError {
            throw Failure(message: "\(inputName): \(error.message)")
        }
    }

    // MARK: Messages

    private func warn(_ message: String) {
        if options.quiet < 1 { report("Warning: \(message)") }
    }

    private func warn(_ list: MessageList) {
        for line in list.lines { warn("\(inputName): \(line)") }
    }

    /// Prints what the checks found, and fails if one of them counts as an error.
    private func judge(_ findings: Findings) throws {
        var hasErrors = false
        for check in Check.allCases {
            guard let count = findings.counts[check], let kept = findings.kept[check] else { continue }
            let level: String
            if options.checks.errors.contains(check) {
                hasErrors = true
                if options.quiet >= 2 { continue }
                level = "ERROR"
            } else if options.checks.warnings.contains(check), options.quiet < 1 {
                level = "Warning"
            } else {
                continue
            }
            for finding in kept {
                report("\(finding.location ?? inputName): \(level) (\(check.rawValue)): \(finding.message)")
            }
            if count > kept.count {
                report("\(inputName): \(level) (\(check.rawValue)): and \(count - kept.count) more")
            }
        }
        guard hasErrors else { return }
        guard options.force else {
            report("ERROR: Input tree has errors, aborting (use -f to force output)")
            throw Failure(message: "", exitCode: 2)
        }
        if options.quiet < 3 { report("Warning: Input tree has errors, output forced") }
    }

    private static func escapedForMake(_ name: String) -> String {
        name.split(separator: " ", omittingEmptySubsequences: false).joined(separator: "\\ ")
    }

    // MARK: Writing

    private func text(of tree: EditableDeviceTree) -> [UInt8] {
        if options.minimumSize != nil || options.padding != nil || options.alignment != nil {
            warn("-S, -p and -a have no effect on dts output")
        }
        let writer = TextWriter(tree)
        warn(writer.losses)
        return Array(writer.text.utf8)
    }

    private func binary(of tree: EditableDeviceTree) throws -> [UInt8] {
        var bytes: [UInt8]
        do {
            bytes = try tree.serialized()
        } catch {
            throw Failure(message: "\(inputName): \(error)")
        }
        var size = bytes.count + (options.padding ?? 0)
        if let minimum = options.minimumSize {
            if minimum < size {
                warn("the binary is \(size) bytes long, more than the \(minimum) of -S")
            }
            size = max(size, minimum)
        }
        if let alignment = options.alignment {
            size = (size + alignment - 1) / alignment * alignment
        }
        bytes.append(contentsOf: repeatElement(0, count: size - bytes.count))
        return bytes
    }
}
