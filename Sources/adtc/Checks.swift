// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import DeviceTreeKit

/// A check that can be switched with -W and -E. The names are those dtc has for the same checks.
enum Check: String, CaseIterable {
    case duplicateNodeNames = "duplicate_node_names"
    case duplicatePropertyNames = "duplicate_property_names"
    case nameProperties = "name_properties"
}

struct CheckLevels: Equatable {
    var warnings = Set(Check.allCases)
    var errors: Set<Check> = []

    mutating func set(
        _ argument: String,
        _ level: WritableKeyPath<CheckLevels, Set<Check>>
    ) throws(OptionError) {
        let off = argument.hasPrefix("no-")
        guard let check = Check(rawValue: off ? String(argument.dropFirst(3)) : argument) else {
            throw .fatal("Unrecognized check name \"\(argument)\"")
        }
        if off {
            self[keyPath: level].remove(check)
        } else {
            self[keyPath: level].insert(check)
        }
    }
}

/// What the checks found.
struct Findings {
    struct Finding: Equatable {
        /// The place in the source text, or `nil` to name the input file.
        var location: String?
        var message: String
    }

    static let limit = MessageList.limit

    /// The first findings of each check.
    private(set) var kept: [Check: [Finding]] = [:]

    /// The number of all findings of each check.
    private(set) var counts: [Check: Int] = [:]

    /// Counts a finding, and makes its text only if it is kept.
    mutating func add(_ check: Check, _ finding: @autoclosure () -> Finding) {
        counts[check, default: 0] += 1
        if kept[check, default: []].count < Self.limit { kept[check, default: []].append(finding()) }
    }
}

extension EditableDeviceTree {
    /// Runs the checks that need nothing but the tree.
    func check(_ findings: inout Findings) {
        var path = NodePath()
        root.check(path: &path, findings: &findings)
    }

    /// The tree with properties and children in the order of their names.
    func sorted() -> EditableDeviceTree {
        EditableDeviceTree(root: root.sorted())
    }
}

extension EditableDeviceTree.Node {
    /// The name for messages.
    var displayName: String { name ?? "(no name)" }

    fileprivate func check(path: inout NodePath, findings: inout Findings) {
        if name == nil {
            findings.add(.nameProperties, .init(message: "\(path): there is no \"name\" property with a name"))
        }
        var names: Set<String> = []
        for property in properties where !names.insert(property.name).inserted {
            findings.add(.duplicatePropertyNames,
                .init(message: "\(path.property(property.name)): Duplicate property name"))
        }
        names = []
        for child in children {
            path.enter(child.displayName)
            if let name = child.name, !names.insert(name).inserted {
                findings.add(.duplicateNodeNames, .init(message: "\(path): Duplicate node name"))
            }
            child.check(path: &path, findings: &findings)
            path.leave()
        }
    }

    fileprivate func sorted() -> EditableDeviceTree.Node {
        func precedes(_ a: String, _ b: String) -> Bool {
            a.utf8.lexicographicallyPrecedes(b.utf8)
        }
        return EditableDeviceTree.Node(
            properties: properties.sorted { precedes($0.name, $1.name) },
            children: children.map { $0.sorted() }.sorted { precedes($0.name ?? "", $1.name ?? "") })
    }
}
