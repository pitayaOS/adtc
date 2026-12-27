// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Darwin

/// A failure of the system, with the text for the user.
struct FileError: Error, Equatable {
    var message: String
}

private var systemMessage: String { String(cString: strerror(errno)) }

/// Reads a whole file, or standard input for `-`. With a limit, reading stops as soon as there are
/// more bytes than that.
func readFile(_ path: String, limit: Int = .max) throws(FileError) -> [UInt8] {
    let descriptor = path == "-" ? STDIN_FILENO : open(path, O_RDONLY)
    guard descriptor >= 0 else {
        throw FileError(message: "Couldn't open \"\(shown(path))\": \(systemMessage)")
    }
    defer { if path != "-" { close(descriptor) } }
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    while true {
        let count = read(descriptor, &buffer, buffer.count)
        if count < 0 {
            if errno == EINTR { continue }
            throw FileError(message: "Error reading \"\(shown(path))\": \(systemMessage)")
        }
        bytes += buffer[..<count]
        if count == 0 || bytes.count > limit { return bytes }
    }
}

/// Writes a whole file, or to standard output for `-`.
func writeFile(_ path: String, _ bytes: [UInt8]) throws(FileError) {
    let descriptor = path == "-" ? STDOUT_FILENO : open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o666)
    guard descriptor >= 0 else {
        throw FileError(message: "Couldn't open output file \(path): \(systemMessage)")
    }
    var rest = bytes[...]
    while !rest.isEmpty {
        let count = rest.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        if count < 0 {
            if errno == EINTR { continue }
            let message = systemMessage
            if path != "-" { close(descriptor) }
            throw FileError(message: "Error writing \"\(shown(path))\": \(message)")
        }
        rest = rest.dropFirst(count)
    }
    if path != "-", close(descriptor) != 0 {
        throw FileError(message: "Error writing \"\(shown(path))\": \(systemMessage)")
    }
}

/// Finds an included file beside the including one, then in the given directories.
func loadInclude(
    _ name: String, includedBy: String, paths: [String], limit: Int
) throws(FileError) -> (name: String, bytes: [UInt8]) {
    guard !name.hasPrefix("/") else { return (name, try readFile(name, limit: limit)) }
    let directory = includedBy.lastIndex(of: "/").map { String(includedBy[...$0]) } ?? ""
    let candidates = [directory + name] + paths.map { $0.hasSuffix("/") ? $0 + name : "\($0)/\(name)" }
    guard var path = candidates.first(where: { access($0, F_OK) == 0 }) else {
        throw FileError(message: "Couldn't open \"\(shown(name))\": \(String(cString: strerror(ENOENT)))")
    }
    // This name alone would mean standard input.
    if path == "-" { path = "./-" }
    return (path, try readFile(path, limit: limit))
}
