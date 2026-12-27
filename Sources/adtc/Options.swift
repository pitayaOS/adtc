// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import DeviceTreeKit

/// A file format, named as on the command line.
enum Format: String {
    case dts, adt, im4p
}

/// What the command line asks for.
struct Options: Equatable {
    var quiet = 0
    var inputFormat: Format?
    var outputFormat: Format?
    var input = "-"
    var output = "-"
    var dependencyFile: String?
    var includePaths: [String] = []
    var minimumSize: Int?
    var padding: Int?
    var alignment: Int?
    var force = false
    var sort = false
    var checks = CheckLevels()
    var maximumFill = TextReader.defaultMaximumFill
}

enum Command: Equatable {
    case help, version
    case convert(Options)
}

enum OptionError: Error, Equatable {
    /// The command line itself is wrong: the usage text comes with the message.
    case usage(String)
    /// An option's meaning or argument is not acceptable.
    case fatal(String)
}

private struct OptionDefinition: Sendable {
    enum Action: Sendable {
        case flag(@Sendable (inout Options) -> Void)
        case argument(@Sendable (inout Options, String) throws(OptionError) -> Void)
        case help, version
        case refused(String, takesArgument: Bool = false)
    }

    var short: Character?
    var long: String
    var help: [String]
    var action: Action

    var takesArgument: Bool {
        switch action {
        case .argument, .refused(_, takesArgument: true): true
        default: false
        }
    }
}

private let definitions: [OptionDefinition] = [
    .init(short: "q", long: "quiet", help: ["Quiet: -q suppress warnings, -qq errors, -qqq all"],
        action: .flag { $0.quiet += 1 }),
    .init(short: "I", long: "in-format", help: [
        "Input formats are:",
        "\tdts  - device tree source text",
        "\tadt  - Apple device tree binary",
        "\tim4p - image4 payload with a device tree binary",
    ], action: .argument { options, value throws(OptionError) in
        options.inputFormat = try format(value, direction: "input")
    }),
    .init(short: "o", long: "out", help: ["Output file"],
        action: .argument { $0.output = $1 }),
    .init(short: "O", long: "out-format", help: [
        "Output formats are:",
        "\tdts - device tree source text",
        "\tadt - Apple device tree binary",
    ], action: .argument { options, value throws(OptionError) in
        let format = try format(value, direction: "output")
        guard format != .im4p else {
            throw .fatal("Output format \"im4p\" is not available: adtc only reads image4 payloads")
        }
        options.outputFormat = format
    }),
    .init(short: "d", long: "out-dependency", help: ["Output dependency file"],
        action: .argument { $0.dependencyFile = $1 }),
    .init(short: "S", long: "space", help: ["Make the binary at least <bytes> long (extra space)"],
        action: .argument { options, value throws(OptionError) in
            options.minimumSize = try size(value, option: "-S")
        }),
    .init(short: "p", long: "pad", help: ["Add padding to the binary of <bytes> long (extra space)"],
        action: .argument { options, value throws(OptionError) in
            options.padding = try size(value, option: "-p")
        }),
    .init(short: "a", long: "align", help: ["Make the binary align to the <bytes> (extra space)"],
        action: .argument { options, value throws(OptionError) in
            let alignment = try size(value, option: "-a")
            guard alignment.nonzeroBitCount == 1 else {
                throw .fatal("Invalid argument \"\(value)\" to -a option")
            }
            options.alignment = alignment
        }),
    .init(short: "f", long: "force", help: ["Try to produce output even if the input tree has errors"],
        action: .flag { $0.force = true }),
    .init(short: "i", long: "include", help: ["Add a path to search for include files"],
        action: .argument { $0.includePaths.append($1) }),
    .init(short: "s", long: "sort",
        help: ["Sort nodes and properties before outputting (useful for comparing trees)"],
        action: .flag { $0.sort = true }),
    .init(short: "W", long: "warning", help: ["Enable/disable warnings (prefix with \"no-\")"]
            + Check.allCases.map { "\t\($0.rawValue)" },
        action: .argument { options, value throws(OptionError) in
            try options.checks.set(value, \.warnings)
        }),
    .init(short: "E", long: "error", help: ["Enable/disable errors (prefix with \"no-\")"],
        action: .argument { options, value throws(OptionError) in
            try options.checks.set(value, \.errors)
        }),
    .init(short: nil, long: "max-fill", help: [
        "Allow lengths after \"/\" in source text to add <bytes> of zeros in all",
        "(default \(TextReader.defaultMaximumFill))",
    ], action: .argument { options, value throws(OptionError) in
        options.maximumFill = try size(value, option: "--max-fill")
    }),
    .init(short: "h", long: "help", help: ["Print this help and exit"], action: .help),
    .init(short: "v", long: "version", help: ["Print version and exit"], action: .version),

    // Options of dtc that are refused, because ignoring them would hide that they have no effect.
    .init(short: "V", long: "out-version", help: [], action: .refused(
        "the binary format has no version number", takesArgument: true)),
    .init(short: "R", long: "reserve", help: [], action: .refused(
        "the binary format has no memory reserve map", takesArgument: true)),
    .init(short: "b", long: "boot-cpu", help: [], action: .refused(
        "the binary format has no field for the boot CPU", takesArgument: true)),
    .init(short: "H", long: "phandle", help: [], action: .refused(
        "handles are ordinary AAPL,phandle properties, and adtc does not generate any",
        takesArgument: true)),
    .init(short: "@", long: "symbols", help: [], action: .refused(
        "the source text has no labels to make symbols from")),
    .init(short: "L", long: "local-fixups", help: [], action: .refused(
        "fixups are for overlays, which Apple device trees do not have")),
    .init(short: "A", long: "auto-alias", help: [], action: .refused(
        "the source text has no labels to make aliases from")),
    .init(short: "T", long: "annotate", help: [], action: .refused(
        "adtc does not write annotations")),
]

private func format(_ name: String, direction: String) throws(OptionError) -> Format {
    if let format = Format(rawValue: name) { return format }
    let reason: String
    switch name {
    case "dtb": reason = "adtc does not convert to or from flattened device trees"
    case "fs": reason = "it describes Linux's /proc/device-tree"
    case "yaml": reason = "it is made for checking Linux device trees"
    case "asm": reason = "it describes a flattened device tree"
    default: throw .fatal("Unknown \(direction) format \"\(name)\"")
    }
    let article = direction == "input" ? "Input" : "Output"
    throw .fatal("\(article) format \"\(name)\" is not available: \(reason)")
}

/// Reads a size as C does: `0x` for hexadecimal, a leading `0` for octal, otherwise decimal.
private func size(_ text: String, option: String) throws(OptionError) -> Int {
    let value: Int? =
        if text.hasPrefix("0x") || text.hasPrefix("0X") {
            UInt32(text.dropFirst(2), radix: 16).map(Int.init)
        } else if text.hasPrefix("0") {
            UInt32(text, radix: 8).map(Int.init)
        } else {
            UInt32(text).map(Int.init)
        }
    guard let value, value <= DeviceTree.maximumValueLength, !text.contains("+") else {
        throw .fatal("Invalid argument \"\(text)\" to \(option) option")
    }
    return value
}

extension Command {
    /// Reads the arguments, without the program's name, in the forms that dtc takes: `-I dts`,
    /// `-Idts`, `-qqs`, `--in-format dts`, `--in-format=dts` and unambiguous beginnings of long
    /// names. Options may follow the input file; `--` ends them.
    init(arguments: [String]) throws(OptionError) {
        var options = Options()
        var files: [String] = []
        var rest = arguments[...]

        /// Returns a command if the option ends the program at once.
        func apply(_ definition: OptionDefinition, _ value: String) throws(OptionError) -> Command? {
            switch definition.action {
            case .flag(let change): change(&options)
            case .argument(let change): try change(&options, value)
            case .help: return .help
            case .version: return .version
            case .refused(let reason, _):
                let name = definition.short.map { "-\($0)" } ?? "--\(definition.long)"
                throw .fatal("Option \(name) is not available: \(reason)")
            }
            return nil
        }

        while let argument = rest.popFirst() {
            if argument == "--" {
                files += rest
                break
            } else if argument.hasPrefix("--") {
                let parts = argument.dropFirst(2)
                    .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let definition = try Self.definition(long: String(parts[0]))
                var value = parts.count > 1 ? String(parts[1]) : nil
                if definition.takesArgument {
                    value = value ?? rest.popFirst()
                    guard value != nil else {
                        throw .usage("option --\(definition.long) requires an argument")
                    }
                } else if value != nil {
                    throw .usage("option --\(definition.long) does not take an argument")
                }
                if let command = try apply(definition, value ?? "") {
                    self = command
                    return
                }
            } else if argument.hasPrefix("-"), argument != "-" {
                var letters = argument.dropFirst()
                while let letter = letters.popFirst() {
                    guard let definition = definitions.first(where: { $0.short == letter }) else {
                        throw .usage("unknown option -\(letter)")
                    }
                    var value = ""
                    if definition.takesArgument {
                        if !letters.isEmpty {
                            value = String(letters)
                            letters = ""
                        } else if let next = rest.popFirst() {
                            value = next
                        } else {
                            throw .usage("option -\(letter) requires an argument")
                        }
                    }
                    if let command = try apply(definition, value) {
                        self = command
                        return
                    }
                }
            } else {
                files.append(argument)
            }
        }

        guard files.count <= 1 else { throw .usage("more than one input file") }
        if let file = files.first { options.input = file }
        guard options.minimumSize == nil || options.padding == nil else {
            throw .fatal("Can't set both -p and -S")
        }
        self = .convert(options)
    }

    private static func definition(long name: String) throws(OptionError) -> OptionDefinition {
        if let exact = definitions.first(where: { $0.long == name }) { return exact }
        let matches = definitions.filter { $0.long.hasPrefix(name) }
        guard let match = matches.first else { throw .usage("unknown option --\(name)") }
        guard matches.count == 1 else { throw .usage("option --\(name) is ambiguous") }
        return match
    }

    static var usage: String {
        var text = "Usage: adtc [options] <input file>\n\nOptions:\n"
        for definition in definitions where !definition.help.isEmpty {
            let argument = definition.takesArgument ? " <arg>" : ""
            let short = definition.short.map { "-\($0), " } ?? "    "
            text += "  \(short)--\(definition.long)\(argument)\n"
            text += definition.help.map { "\t\($0)\n" }.joined()
        }
        return text
    }
}
