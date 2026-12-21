import Foundation

/// Wire protocol constants (little-endian binary) shared with Android Kiosk client.
enum WireProtocol {
    static let videoMagic: UInt32 = 0x564D5456 // "VMTV"
    static let touchMagic: UInt32 = 0x544D5456 // "TMTV"
    static let keyMagic: UInt32 = 0x56544D4B   // "KMTV" (little-endian 'K','M','T','V')
    static let pointerMagic: UInt32 = 0x56544D50 // "PMTV" (little-endian 'P','M','T','V')
    static let controlMagic: UInt32 = 0x434D5456 // "CMTV"
    static let version: UInt8 = 1

    /// Video fragment header (24 bytes, little-endian):
    /// magic(4) | version(1) | flags(1: bit0=IDR, bit1=HEVC) | fragIndex(2) |
    /// fragCount(2) | reserved(2) | frameSeq(4) | captureTsUs(8)
    static let videoHeaderBytes = 24

    /// Touch packet header (16 bytes, little-endian):
    /// magic(4) | version(1) | pointerCount(1) | reserved(2) | timestampUs(8)
    /// Followed by pointerCount * 24-byte PointerRecord:
    /// slot(1) | phase(1: 0=down,1=move,2=up,3=cancel) | toolType(1) | pad(1) |
    /// normX(4 float) | normY(4 float) | pressure(4 float) | major(4 float) | minor(4 float)
    static let touchHeaderBytes = 16
    static let pointerRecordBytes = 24
}

struct TouchPointer {
    var slot: UInt8
    var phase: UInt8
    var toolType: UInt8
    var normX: Float
    var normY: Float
    var pressure: Float
    var major: Float
    var minor: Float
}

struct TouchFrame {
    var timestampUs: UInt64
    var pointers: [TouchPointer]

    static func decode(from data: Data) -> TouchFrame? {
        guard data.count >= WireProtocol.touchHeaderBytes else { return nil }
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        guard magic == WireProtocol.touchMagic else { return nil }
        let version = data[4]
        guard version == WireProtocol.version else { return nil }
        let count = Int(data[5])
        let needed = WireProtocol.touchHeaderBytes + count * WireProtocol.pointerRecordBytes
        guard data.count >= needed else { return nil }
        let ts = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
        var pointers: [TouchPointer] = []
        pointers.reserveCapacity(count)
        for i in 0..<count {
            let base = WireProtocol.touchHeaderBytes + i * WireProtocol.pointerRecordBytes
            let p = data.withUnsafeBytes { raw -> TouchPointer in
                TouchPointer(
                    slot: raw.loadUnaligned(fromByteOffset: base, as: UInt8.self),
                    phase: raw.loadUnaligned(fromByteOffset: base + 1, as: UInt8.self),
                    toolType: raw.loadUnaligned(fromByteOffset: base + 2, as: UInt8.self),
                    normX: raw.loadUnaligned(fromByteOffset: base + 4, as: Float.self),
                    normY: raw.loadUnaligned(fromByteOffset: base + 8, as: Float.self),
                    pressure: raw.loadUnaligned(fromByteOffset: base + 12, as: Float.self),
                    major: raw.loadUnaligned(fromByteOffset: base + 16, as: Float.self),
                    minor: raw.loadUnaligned(fromByteOffset: base + 20, as: Float.self)
                )
            }
            pointers.append(p)
        }
        return TouchFrame(timestampUs: ts, pointers: pointers)
    }
}

struct KeyEvent {
    var down: UInt8      // 0=up, 1=down, 2=tap (down+up)
    var modifiers: UInt8 // bit0=shift
    var hidPage: UInt32
    var hidUsage: UInt32

    static func decode(from data: Data) -> KeyEvent? {
        guard data.count >= 16 else { return nil }
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        guard magic == WireProtocol.keyMagic else { return nil }
        guard data[4] == WireProtocol.version else { return nil }
        let down = data[5]
        let mods = data[6]
        let page = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }
        let usage = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }
        return KeyEvent(down: down, modifiers: mods, hidPage: page, hidUsage: usage)
    }
}

/// Mouse / trackpad pointer or scroll packet ("PMTV", 24 bytes little-endian):
/// magic(4) | version(1) | kind(1: 0=absolute pointer, 1=scroll wheel) | buttons(2) |
/// x(4 float) | y(4 float) | timestampUs(8 uint64)
struct PointerEvent {
    var kind: UInt8      // 0 = absolute pointer (0..1), 1 = scroll (dx, dy)
    var buttons: UInt16  // bit0=left, bit1=right, bit2=middle, bit3=back, bit4=forward
    var x: Float
    var y: Float
    var timestampUs: UInt64

    static func decode(from data: Data) -> PointerEvent? {
        guard data.count >= 24 else { return nil }
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        guard magic == WireProtocol.pointerMagic else { return nil }
        guard data[4] == WireProtocol.version else { return nil }
        let kind = data[5]
        let buttons = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 6, as: UInt16.self) }
        let x = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Float.self) }
        let y = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: Float.self) }
        let ts = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self) }
        return PointerEvent(kind: kind, buttons: buttons, x: x, y: y, timestampUs: ts)
    }
}
