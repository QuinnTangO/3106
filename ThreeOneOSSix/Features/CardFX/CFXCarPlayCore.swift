// SPDX-License-Identifier: GPL-3.0-only
// Pure .cpbitmap container parsing, layout checks and byte packing (Foundation only).

import Foundation

enum CFXCPChannelOrder: String {
    case bgra
    case rgba
}

struct CFXCPTrailerInfo: Equatable {
    let width: Int
    let height: Int
    let format: UInt32
    let count: UInt32
    let metadataLength: Int
    /// Word at distance 28 from EOF (immediately before metadataLength); preserved verbatim.
    let reservedWord: UInt32
    let alignedWidth: Int?
    let pixelLength: Int?
    let fileByteCount: Int?
}

enum CFXCarPlayCore {
    static let magic: UInt32 = 0xDCB543A2
    static let expectedCount: UInt32 = 1
    static let trailerByteCount = 28
    static let maxDimension = 16_384
    static let maxMetadataBytes = 64 * 1024 * 1024
    static let maxPixelBytes = 128 * 1024 * 1024
    static let maxFileBytes = 256 * 1024 * 1024
    static let metadataSignature = Data("bplist00".utf8)

    private static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendUInt32LE(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }

    private static func makeInfo(
        metadataLength: Int,
        width: Int,
        height: Int,
        format: UInt32,
        count: UInt32,
        reservedWord: UInt32,
        totalByteCount: Int?
    ) -> CFXCPTrailerInfo? {
        guard metadataLength >= 0, metadataLength <= maxMetadataBytes,
              width >= 1, width <= maxDimension, height >= 1, height <= maxDimension,
              format <= 1, count == expectedCount else { return nil }
        if let total = totalByteCount {
            guard total >= trailerByteCount + metadataLength else { return nil }
            let pixelLength = total - trailerByteCount - metadataLength
            guard pixelLength > 0, pixelLength <= maxPixelBytes else { return nil }
            // Upstream stride rule: unique alignedWidth among {16,8,4,1} pixel alignments
            // satisfying alignedWidth * height * 4 == pixelLength.
            let candidates = Set([16, 8, 4, 1].map { ((width + $0 - 1) / $0) * $0 })
            let matching = candidates.filter { $0 * height * 4 == pixelLength }.sorted()
            guard matching.count == 1, let aligned = matching.first else { return nil }
            return CFXCPTrailerInfo(width: width, height: height, format: format, count: count,
                                    metadataLength: metadataLength, reservedWord: reservedWord,
                                    alignedWidth: aligned, pixelLength: pixelLength,
                                    fileByteCount: total)
        }
        let aligned = ((width + 15) / 16) * 16
        return CFXCPTrailerInfo(width: width, height: height, format: format, count: count,
                                metadataLength: metadataLength, reservedWord: reservedWord,
                                alignedWidth: aligned, pixelLength: aligned * height * 4,
                                fileByteCount: nil)
    }

    /// Parses the 28-byte trailer at EOF. Byte offsets within those 28 bytes:
    ///   0..<4   word(28) reserved/flags (preserved from template)
    ///   4..<8   word(24) metadataLength
    ///   8..<12  word(20) width
    ///   12..<16 word(16) height
    ///   16..<20 word(12) format (0 = opaque/no-alpha, 1 = premultiplied alpha)
    ///   20..<24 word(8)  image count (must be 1)
    ///   24..<28 word(4)  magic 0xDCB543A2
    static func parseTrailer(_ trailer28: Data) -> CFXCPTrailerInfo? {
        guard trailer28.count == trailerByteCount else { return nil }
        let b = [UInt8](trailer28)
        guard readUInt32LE(b, 24) == magic else { return nil }
        return makeInfo(
            metadataLength: Int(readUInt32LE(b, 4)),
            width: Int(readUInt32LE(b, 8)),
            height: Int(readUInt32LE(b, 12)),
            format: readUInt32LE(b, 16),
            count: readUInt32LE(b, 20),
            reservedWord: readUInt32LE(b, 0),
            totalByteCount: nil
        )
    }

    static func parseTrailer(_ trailer28: Data, totalByteCount: Int) -> CFXCPTrailerInfo? {
        guard trailer28.count == trailerByteCount else { return nil }
        let b = [UInt8](trailer28)
        guard readUInt32LE(b, 24) == magic else { return nil }
        return makeInfo(
            metadataLength: Int(readUInt32LE(b, 4)),
            width: Int(readUInt32LE(b, 8)),
            height: Int(readUInt32LE(b, 12)),
            format: readUInt32LE(b, 16),
            count: readUInt32LE(b, 20),
            reservedWord: readUInt32LE(b, 0),
            totalByteCount: totalByteCount
        )
    }

    static func isValidMetadata(_ metadata: Data) -> Bool {
        guard metadata.starts(with: metadataSignature) else { return false }
        return (try? PropertyListSerialization.propertyList(from: metadata, options: [], format: nil)) != nil
    }

    static func parseFile(_ data: Data) -> CFXCPTrailerInfo? {
        guard data.count >= trailerByteCount + 4, data.count <= maxFileBytes else { return nil }
        let bytes = Data(data)
        guard let info = parseTrailer(bytes.subdata(in: (bytes.count - trailerByteCount)..<bytes.count),
                                      totalByteCount: bytes.count) else { return nil }
        guard let layout = pixelPayloadLayout(info: info) else { return nil }
        if info.metadataLength > 0 {
            let metadata = bytes.subdata(in: layout.metadataRange)
            guard isValidMetadata(metadata) else { return nil }
        }
        return info
    }

    /// Returns byte stride (`alignedWidth * 4`), pixel payload byte count and the metadata
    /// byte range inside the file (excluding the final 28-byte trailer). Validates bounds.
    static func pixelPayloadLayout(info: CFXCPTrailerInfo) -> (stride: Int, pixelLength: Int, metadataRange: Range<Int>)? {
        guard let aligned = info.alignedWidth, aligned >= info.width,
              let pixelLength = info.pixelLength, pixelLength > 0 else { return nil }
        let (stride, mulOverflow) = aligned.multipliedReportingOverflow(by: 4)
        guard !mulOverflow, stride > 0 else { return nil }
        let (computedPixelLength, rowOverflow) = stride.multipliedReportingOverflow(by: info.height)
        guard !rowOverflow, computedPixelLength == pixelLength, pixelLength <= maxPixelBytes else { return nil }
        let (metaEnd, metaOverflow) = pixelLength.addingReportingOverflow(info.metadataLength)
        guard !metaOverflow, metaEnd + trailerByteCount >= metaEnd else { return nil }
        if let total = info.fileByteCount {
            guard metaEnd + trailerByteCount == total else { return nil }
        }
        return (stride: stride, pixelLength: pixelLength,
                metadataRange: pixelLength..<metaEnd)
    }

    static func extractMetadata(fromFile data: Data) -> Data? {
        let bytes = Data(data)
        guard let info = parseFile(bytes),
              let layout = pixelPayloadLayout(info: info) else { return nil }
        return bytes.subdata(in: layout.metadataRange)
    }

    static func extractPixels(fromFile data: Data) -> Data? {
        let bytes = Data(data)
        guard let info = parseFile(bytes),
              let layout = pixelPayloadLayout(info: info) else { return nil }
        return bytes.subdata(in: 0..<layout.pixelLength)
    }

    /// Repacks tightly-packed `width*height*4` rows into padded `stride` rows (zero-filled tail).
    static func padRowsToStride(pixels: [UInt8], width: Int, height: Int, stride: Int) -> [UInt8]? {
        guard width > 0, height > 0, stride >= width * 4, stride * height <= maxPixelBytes,
              pixels.count == width * height * 4 else { return nil }
        let tightRow = width * 4
        var out = [UInt8](repeating: 0, count: stride * height)
        for row in 0..<height {
            let srcStart = row * tightRow
            let dstStart = row * stride
            for i in 0..<tightRow {
                out[dstStart + i] = pixels[srcStart + i]
            }
        }
        return out
    }

    /// Unpacks `stride`-spaced rows back into tightly-packed `width*height*4` bytes.
    static func unpackRows(_ pixels: [UInt8], width: Int, height: Int, stride: Int) -> [UInt8]? {
        guard width > 0, height > 0, stride >= width * 4,
              pixels.count == stride * height else { return nil }
        let tightRow = width * 4
        var out = [UInt8](repeating: 0, count: tightRow * height)
        for row in 0..<height {
            let srcStart = row * stride
            let dstStart = row * tightRow
            for i in 0..<tightRow {
                out[dstStart + i] = pixels[srcStart + i]
            }
        }
        return out
    }

    /// Swaps byte 0 (B vs R) and byte 2 (R vs B) in each 4-byte pixel when channel order changes.
    static func convertChannelOrder(pixels: [UInt8], from: CFXCPChannelOrder, to: CFXCPChannelOrder) -> [UInt8]? {
        guard pixels.count % 4 == 0 else { return nil }
        if from == to { return pixels }
        var out = pixels
        var i = 0
        while i + 3 < out.count {
            let tmp = out[i]
            out[i] = out[i + 2]
            out[i + 2] = tmp
            i += 4
        }
        return out
    }

    /// Rebuilds a `.cpbitmap` from raw pixel bytes (BGRA or RGBA matching the chosen order),
    /// preserving the template's binary metadata and reserved header word, and writing new
    /// width/height/format into the 28-byte trailer.
    static func buildCPBitmap(
        pixels: [UInt8],
        width: Int,
        height: Int,
        templateTrailerOrMetadata: Data,
        format: UInt32? = nil
    ) -> Data? {
        guard width >= 1, width <= maxDimension, height >= 1, height <= maxDimension else { return nil }
        let template = Data(templateTrailerOrMetadata)
        var metadata = Data()
        var reserved: UInt32 = 0
        var templateFormat: UInt32 = 0
        var templateAlignedWidth: Int?

        if let info = parseFile(template), let layout = pixelPayloadLayout(info: info) {
            metadata = template.subdata(in: layout.metadataRange)
            reserved = info.reservedWord
            templateFormat = info.format
            templateAlignedWidth = info.alignedWidth
        } else if template.count >= trailerByteCount,
                  let info = parseTrailer(
                    template.subdata(in: (template.count - trailerByteCount)..<template.count)
                  ),
                  info.metadataLength == template.count - trailerByteCount {
            metadata = template.subdata(in: 0..<(template.count - trailerByteCount))
            reserved = info.reservedWord
            templateFormat = info.format
        } else {
            return nil
        }

        let effectiveFormat = format ?? templateFormat
        guard effectiveFormat <= 1 else { return nil }
        if metadata.count > 0 {
            guard isValidMetadata(metadata) else { return nil }
        }

        let alignedWidth: Int
        if let tw = templateAlignedWidth, tw >= width {
            alignedWidth = tw
        } else {
            alignedWidth = ((width + 15) / 16) * 16
        }
        let stride = alignedWidth * 4
        let paddedPixels: [UInt8]
        if pixels.count == width * height * 4 {
            guard let padded = padRowsToStride(pixels: pixels, width: width, height: height, stride: stride) else { return nil }
            paddedPixels = padded
        } else if pixels.count == stride * height {
            paddedPixels = pixels
        } else if let tw = templateAlignedWidth, tw * height * 4 == pixels.count,
                  let tight = unpackRows(pixels, width: width, height: height, stride: tw * 4),
                  let padded = padRowsToStride(pixels: tight, width: width, height: height, stride: stride) {
            paddedPixels = padded
        } else {
            return nil
        }

        var out = Data(paddedPixels)
        guard metadata.count <= maxMetadataBytes, metadata.count <= Int(UInt32.max) else { return nil }
        out.append(metadata)

        var trailer: [UInt8] = []
        trailer.reserveCapacity(trailerByteCount)
        appendUInt32LE(reserved, to: &trailer)
        appendUInt32LE(UInt32(metadata.count), to: &trailer)
        appendUInt32LE(UInt32(width), to: &trailer)
        appendUInt32LE(UInt32(height), to: &trailer)
        appendUInt32LE(effectiveFormat, to: &trailer)
        appendUInt32LE(expectedCount, to: &trailer)
        appendUInt32LE(magic, to: &trailer)
        out.append(contentsOf: trailer)
        return out
    }
}
