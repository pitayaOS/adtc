// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Names in the input may be of any length and hold any character, and a small file can give a
// message for each of very many nodes. What is printed is limited here.

/// The text as it may appear in a message: without control characters, and shortened.
func shown(_ text: String) -> String {
    let limit = 64
    let scalars = text.unicodeScalars
    var result = String.UnicodeScalarView()
    for scalar in scalars.prefix(limit) {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: result.append(".")
        default: result.append(scalar)
        }
    }
    let isLonger = scalars.index(scalars.startIndex, offsetBy: limit, limitedBy: scalars.endIndex)
        .map { $0 < scalars.endIndex } ?? false
    return String(result) + (isLonger ? "..." : "")
}

/// The place of a node, whose text is made only when a message needs it.
struct NodePath: CustomStringConvertible {
    private var names: [String] = []

    mutating func enter(_ name: String) {
        names.append(name)
    }

    mutating func leave() {
        names.removeLast()
    }

    var description: String { "/" + names.map(shown).joined(separator: "/") }

    /// The place of one of the node's properties.
    func property(_ name: String) -> String { "\(self):\(shown(name))" }
}

/// Messages of one kind: the first ones, and the number of all.
struct MessageList {
    static let limit = 100

    private(set) var kept: [String] = []
    private(set) var count = 0

    /// Counts a message, and makes its text only if it is kept.
    mutating func add(_ message: @autoclosure () -> String) {
        count += 1
        if kept.count < Self.limit { kept.append(message()) }
    }

    /// The kept messages, and a last one for those that are not.
    var lines: [String] {
        count > kept.count ? kept + ["and \(count - kept.count) more"] : kept
    }
}
