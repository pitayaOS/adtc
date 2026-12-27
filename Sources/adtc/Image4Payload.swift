// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Compression

/// A reason why an image4 payload cannot be read.
struct PayloadError: Error, Equatable {
    var message: String

    init(_ message: String) {
        self.message = message
    }
}

/// An image4 payload: a DER sequence of the string "IM4P", a type of four characters, a
/// description, the data, and optionally the keys of encrypted data and more fields.
struct Image4Payload {
    /// The type, such as `dtre` for a device tree.
    var type: String

    /// The data, no longer compressed.
    var content: [UInt8]

    /// Descriptions of bytes that belong to nothing.
    var leftovers: [String] = []

    /// The most that compressed data may expand to.
    static let maximumContentSize = 64 << 20

    static func matches(_ bytes: [UInt8]) -> Bool {
        var reader = DERReader(bytes[...])
        guard var fields = try? DERReader(reader.read(.sequence)) else { return false }
        return (try? fields.read(.ia5String).elementsEqual("IM4P".utf8)) == true
    }

    init(_ bytes: [UInt8]) throws(PayloadError) {
        var file = DERReader(bytes[...])
        var fields = DERReader(try file.read(.sequence))
        guard try fields.read(.ia5String).elementsEqual("IM4P".utf8) else {
            throw PayloadError("not an image4 payload")
        }
        type = String(decoding: try fields.read(.ia5String), as: UTF8.self)
        _ = try fields.read(.ia5String)
        let data = try fields.read(.octetString)
        guard fields.nextTag != DERReader.Tag.octetString.rawValue else {
            throw PayloadError("the image4 payload is encrypted")
        }
        content = try Self.decompressed(data, leftovers: &leftovers)
        if !file.isAtEnd { leftovers.append("bytes after the image4 payload") }
    }

    private static func decompressed(
        _ data: ArraySlice<UInt8>, leftovers: inout [String]
    ) throws(PayloadError) -> [UInt8] {
        if data.starts(with: "complzss".utf8) { return try decompressedLZSS(data, leftovers: &leftovers) }
        if data.starts(with: "bvx".utf8) {
            // The decoder does not tell where it stopped, but LZFSE data ends with this mark.
            if !data.suffix(4).elementsEqual("bvx$".utf8) { leftovers.append("bytes after the LZFSE data") }
            return try decompressedLZFSE(Array(data))
        }
        return Array(data)
    }

    private static func decompressedLZFSE(_ data: [UInt8]) throws(PayloadError) -> [UInt8] {
        // The decoder does not tell a full buffer from one that was too small, so the buffer is
        // enlarged until some of it is left over.
        var capacity = min(max(data.count * 4, 1 << 16), maximumContentSize + 1)
        while true {
            let output = [UInt8](unsafeUninitializedCapacity: capacity) { buffer, count in
                count = compression_decode_buffer(
                    buffer.baseAddress!, capacity, data, data.count, nil, COMPRESSION_LZFSE)
            }
            guard !output.isEmpty else { throw PayloadError("the LZFSE data is damaged") }
            if output.count < capacity { return output }
            guard capacity <= maximumContentSize else {
                throw PayloadError("the data expands to more than \(maximumContentSize) bytes")
            }
            capacity = min(capacity * 2, maximumContentSize + 1)
        }
    }

    /// Expands LZSS data after its header, whose numbers are big-endian: the signature (8 bytes),
    /// the Adler-32 checksum of the expanded data, its size, and the size of the compressed data.
    private static func decompressedLZSS(
        _ data: ArraySlice<UInt8>, leftovers: inout [String]
    ) throws(PayloadError) -> [UInt8] {
        let headerSize = 0x180
        guard data.count >= headerSize else { throw PayloadError("the LZSS header is incomplete") }
        func field(_ offset: Int) -> UInt32 {
            data.dropFirst(offset).prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
        }
        let size = Int(field(12))
        let compressedSize = Int(field(16))
        guard size <= maximumContentSize else {
            throw PayloadError("the data expands to more than \(maximumContentSize) bytes")
        }
        guard compressedSize <= data.count - headerSize else {
            throw PayloadError("the LZSS data is incomplete")
        }
        var input = data.dropFirst(headerSize).prefix(compressedSize)
        let output = expandLZSS(&input, limit: size)
        guard output.count == size, adler32(output) == field(8) else {
            throw PayloadError("the LZSS data is damaged")
        }
        if !input.isEmpty || data.count > headerSize + compressedSize {
            leftovers.append("bytes after the LZSS data")
        }
        return output
    }
}

/// Expands LZSS data with a window of 4096 bytes and matches of 3 to 18 bytes.
///
/// A byte of flags, lowest bit first, tells for each of the next eight items whether it is a
/// literal byte (1) or a match (0). A match is two bytes: the low 8 bits of a window position,
/// then its high 4 bits and the length less 3. The window starts out as spaces, and the output
/// goes into it from position 4096 - 18 on. What is left of the input stays in `input`.
private func expandLZSS(_ input: inout ArraySlice<UInt8>, limit: Int) -> [UInt8] {
    let windowSize = 4096
    let firstPosition = windowSize - 18
    var output: [UInt8] = []
    output.reserveCapacity(limit)
    while output.count < limit, let flags = input.popFirst() {
        for bit in 0..<8 {
            guard output.count < limit, let first = input.popFirst() else { return output }
            if flags >> bit & 1 == 1 {
                output.append(first)
                continue
            }
            guard let second = input.popFirst() else { return output }
            let position = Int(first) | Int(second & 0xf0) << 4
            let length = min(Int(second & 0x0f) + 3, limit - output.count)
            var distance = (firstPosition + output.count - position) & (windowSize - 1)
            if distance == 0 { distance = windowSize }
            for _ in 0..<length {
                let source = output.count - distance
                output.append(source < 0 ? UInt8(ascii: " ") : output[source])
            }
        }
    }
    return output
}

private func adler32(_ bytes: [UInt8]) -> UInt32 {
    var low: UInt32 = 1
    var high: UInt32 = 0
    for byte in bytes {
        low = (low + UInt32(byte)) % 65521
        high = (high + low) % 65521
    }
    return high << 16 | low
}

/// Reads DER values one after the other.
private struct DERReader {
    enum Tag: UInt8 {
        case octetString = 0x04
        case ia5String = 0x16
        case sequence = 0x30
    }

    private var rest: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) {
        rest = bytes
    }

    var nextTag: UInt8? { rest.first }
    var isAtEnd: Bool { rest.isEmpty }

    /// Reads a value with the given tag and returns its content.
    mutating func read(_ tag: Tag) throws(PayloadError) -> ArraySlice<UInt8> {
        guard rest.popFirst() == tag.rawValue, let first = rest.popFirst() else {
            throw PayloadError("the image4 payload is damaged")
        }
        var length = Int(first)
        if first >= 0x80 {
            let count = Int(first & 0x7f)
            guard (1...4).contains(count), rest.count >= count else {
                throw PayloadError("the image4 payload is damaged")
            }
            length = rest.prefix(count).reduce(0) { $0 << 8 | Int($1) }
            rest = rest.dropFirst(count)
        }
        guard length <= rest.count else { throw PayloadError("the image4 payload is incomplete") }
        defer { rest = rest.dropFirst(length) }
        return rest.prefix(length)
    }
}
