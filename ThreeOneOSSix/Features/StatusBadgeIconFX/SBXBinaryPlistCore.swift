import Foundation

/// Foundation-independent UID wrapper for keyed archive references.
struct SBXPlistUID: Hashable {
    let value: UInt32

    init(value: UInt32) {
        self.value = value
    }
}

/// Typed property-list value tree for the binary plist encoder.
indirect enum SBXPlistValue {
    case dict([(String, SBXPlistValue)])
    case array([SBXPlistValue])
    case string(String)
    case int(Int)
    case double(Double)
    case data(Data)
    case bool(Bool)
    case uid(SBXPlistUID)
}

/// Pure Foundation binary plist (`bplist00`) writer with NSKeyedArchiver UID support.
/// Ported from Facet's `BinaryPlist.swift` (GPL-3.0) with double/data support.
enum SBXBinaryPlistCore {
    static func encode(_ root: SBXPlistValue) -> Data {
        var nodes: [SBXPlistValue] = []
        var refs: [[Int]] = []

        func register(_ value: SBXPlistValue) -> Int {
            let index = nodes.count
            nodes.append(value)
            refs.append([])
            switch value {
            case .dict(let pairs):
                var childRefs: [Int] = []
                for (key, _) in pairs {
                    childRefs.append(register(.string(key)))
                }
                for (_, child) in pairs {
                    childRefs.append(register(child))
                }
                refs[index] = childRefs
            case .array(let items):
                refs[index] = items.map { register($0) }
            default:
                break
            }
            return index
        }

        let top = register(root)
        let refSize = nodes.count < 256 ? 1 : (nodes.count < 65_536 ? 2 : 4)

        func beBytes(_ value: UInt64, _ count: Int) -> [UInt8] {
            var out: [UInt8] = []
            for shift in stride(from: (count - 1) * 8, through: 0, by: -8) {
                out.append(UInt8((value >> UInt64(shift)) & 0xFF))
            }
            return out
        }

        func marker(_ base: UInt8, _ count: Int) -> [UInt8] {
            if count < 15 { return [base | UInt8(count)] }
            if count < 65_536 {
                return [base | 0x0F, 0x11, UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)]
            }
            return [
                base | 0x0F, 0x12,
                UInt8((count >> 24) & 0xFF), UInt8((count >> 16) & 0xFF),
                UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF),
            ]
        }

        var body = Data("bplist00".utf8)
        var offsets: [Int] = []

        for (index, node) in nodes.enumerated() {
            offsets.append(body.count)
            switch node {
            case .dict:
                let childRefs = refs[index]
                body.append(contentsOf: marker(0xD0, childRefs.count / 2))
                for ref in childRefs {
                    body.append(contentsOf: beBytes(UInt64(ref), refSize))
                }
            case .array:
                let childRefs = refs[index]
                body.append(contentsOf: marker(0xA0, childRefs.count))
                for ref in childRefs {
                    body.append(contentsOf: beBytes(UInt64(ref), refSize))
                }
            case .string(let text):
                if text.unicodeScalars.allSatisfy({ $0.value < 128 }) {
                    let bytes = Array(text.utf8)
                    body.append(contentsOf: marker(0x50, bytes.count))
                    body.append(contentsOf: bytes)
                } else {
                    let units = Array(text.utf16)
                    body.append(contentsOf: marker(0x60, units.count))
                    for unit in units {
                        body.append(UInt8((unit >> 8) & 0xFF))
                        body.append(UInt8(unit & 0xFF))
                    }
                }
            case .int(let value):
                if value < 0 {
                    body.append(0x13)
                    body.append(contentsOf: beBytes(UInt64(bitPattern: Int64(value)), 8))
                } else if value <= 0xFF {
                    body.append(0x10)
                    body.append(contentsOf: beBytes(UInt64(value), 1))
                } else if value <= 0xFFFF {
                    body.append(0x11)
                    body.append(contentsOf: beBytes(UInt64(value), 2))
                } else if value <= 0xFFFF_FFFF {
                    body.append(0x12)
                    body.append(contentsOf: beBytes(UInt64(value), 4))
                } else {
                    body.append(0x13)
                    body.append(contentsOf: beBytes(UInt64(value), 8))
                }
            case .double(let value):
                body.append(0x23)
                body.append(contentsOf: beBytes(value.bitPattern, 8))
            case .data(let value):
                body.append(contentsOf: marker(0x40, value.count))
                body.append(value)
            case .bool(let value):
                body.append(value ? 0x09 : 0x08)
            case .uid(let uid):
                let value = UInt64(uid.value)
                let bytes: [UInt8]
                if value < 0x100 {
                    bytes = [UInt8(value)]
                } else if value < 0x1_0000 {
                    bytes = beBytes(value, 2)
                } else if value < 0x1_0000_0000 {
                    bytes = beBytes(value, 4)
                } else {
                    bytes = beBytes(value, 8)
                }
                body.append(0x80 | UInt8(bytes.count - 1))
                body.append(contentsOf: bytes)
            }
        }

        let offsetTableOffset = body.count
        let offsetSize = offsetTableOffset < 0x100 ? 1 : (offsetTableOffset < 0x10000 ? 2 : 4)
        for offset in offsets {
            body.append(contentsOf: beBytes(UInt64(offset), offsetSize))
        }

        var trailer = Data(repeating: 0, count: 6)
        trailer.append(UInt8(offsetSize))
        trailer.append(UInt8(refSize))
        trailer.append(contentsOf: beBytes(UInt64(nodes.count), 8))
        trailer.append(contentsOf: beBytes(UInt64(top), 8))
        trailer.append(contentsOf: beBytes(UInt64(offsetTableOffset), 8))

        body.append(trailer)
        return body
    }
}
