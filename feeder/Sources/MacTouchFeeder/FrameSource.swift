import CoreVideo
import Darwin
import Foundation
import Accelerate

protocol FrameSource {
    func start(onFrame: @escaping (CVPixelBuffer, UInt64) -> Void) throws
    func stop()
}

final class ShmFrameSource: FrameSource {
    private let shmPath: String
    private let width: Int
    private let height: Int

    init(shmPath: String, width: Int, height: Int) {
        self.shmPath = shmPath
        self.width = width
        self.height = height
    }

    func start(onFrame: @escaping (CVPixelBuffer, UInt64) -> Void) throws {
        print("[FrameSource] SHM source ready: path=\(shmPath) \(width)x\(height)")
    }

    func stop() {}
}

/// Connects to ikernel's --panel-port (hostlink.h) over TCP:
/// - Receives 'IDFB' RGBA8888 frames directly into CVPixelBuffer for VideoToolbox
/// - Sends 'IDTM' + 'IDTC' multitouch events directly back into ikernel's native Touchscreen
final class PanelLinkFrameSource: FrameSource {
    private let host: String
    private let port: UInt16
    private var shmBase: UnsafeMutableRawPointer? = nil
    private let shmSize: Int = 64 * 1024 * 1024
    private var running = false
    private var sockFd: Int32 = -1
    private let writeLock = NSLock()
    private var thread: Thread?

    // Hardware cursor plane state ('IDCB' + 'IDCP')
    private var cursorW: Int = 0
    private var cursorH: Int = 0
    private var cursorRGBA: [UInt8] = []
    private var cursorX: Int = 0
    private var cursorY: Int = 0
    private var cursorDstW: Int = 0
    private var cursorDstH: Int = 0
    private var cursorVisible: Bool = false
    private var lastShmSlot: Int = -1
    private var lastShmW: Int = 0
    private var lastShmH: Int = 0
    private var cursorCompositePB: CVPixelBuffer? = nil
    private var cursorCompositeW: Int = 0
    private var cursorCompositeH: Int = 0

    private static let magicIDFB: UInt32 = 0x42464449 // "IDFB"
    private static let magicIDSH: UInt32 = 0x48534449 // "IDSH" (zero-copy NVDIMM slot 0/1)
    private static let magicIDCB: UInt32 = 0x42434449 // "IDCB"
    private static let magicIDCP: UInt32 = 0x50434449 // "IDCP"
    private static let magicIDCU: UInt32 = 0x55434449 // "IDCU"
    private static let magicIDCX: UInt32 = 0x58434449 // "IDCX"
    private static let magicIDTC: UInt32 = 0x43544449 // "IDTC"
    private static let magicIDPT: UInt32 = 0x54504449 // "IDPT"
    private static let magicIDCR: UInt32 = 0x52434449 // "IDCR"
    private static let magicIDTM: UInt32 = 0x4D544449 // "IDTM"
    private static let magicIDKY: UInt32 = 0x594B4449 // "IDKY"

    init(host: String = "127.0.0.1", port: UInt16 = 27042, shmPath: String? = nil) {
        self.host = host
        self.port = port
        if let path = shmPath, !path.isEmpty {
            let fd = Darwin.open(path, O_RDONLY)
            if fd >= 0 {
                let p = Darwin.mmap(nil, shmSize, PROT_READ, MAP_SHARED, fd, off_t(192 * 1024 * 1024))
                Darwin.close(fd)
                if p != MAP_FAILED, let ptr = p {
                    self.shmBase = ptr
                    print("[PanelLink] Zero-copy NVDIMM scanout mapped: \(path) @192MiB")
                }
            }
        }
    }

    func start(onFrame: @escaping (CVPixelBuffer, UInt64) -> Void) throws {
        running = true
        let t = Thread { [weak self] in
            self?.runLoop(onFrame: onFrame)
        }
        t.name = "PanelLinkFrameSource"
        t.qualityOfService = .userInteractive
        t.start()
        self.thread = t
    }

    func stop() {
        running = false
        writeLock.lock()
        if sockFd >= 0 {
            Darwin.close(sockFd)
            sockFd = -1
        }
        writeLock.unlock()
    }

    func sendTouch(monotonicNs: UInt64, finger: UInt32, phase: UInt32, xNorm: Float, yNorm: Float) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard sockFd >= 0 else { return }

        var pkt = Data(capacity: 40)
        // IDTM (20 bytes): u32 'IDTM', u64 ns, u64 0
        appendLE(&pkt, Self.magicIDTM)
        appendLE(&pkt, monotonicNs)
        appendLE(&pkt, UInt64(0))
        // IDTC (20 bytes): u32 'IDTC', u32 finger, u32 phase, f32 x, f32 y
        appendLE(&pkt, Self.magicIDTC)
        appendLE(&pkt, finger)
        appendLE(&pkt, phase)
        appendLE(&pkt, xNorm.bitPattern)
        appendLE(&pkt, yNorm.bitPattern)

        pkt.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(sockFd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func sendRawIDKY(page: UInt32, usage: UInt32, down: UInt32) {
        guard sockFd >= 0 else { return }
        var pkt = Data(capacity: 20)
        appendLE(&pkt, Self.magicIDKY)
        appendLE(&pkt, page)
        appendLE(&pkt, usage)
        appendLE(&pkt, down)
        appendLE(&pkt, UInt32(0))
        pkt.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(sockFd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    func sendKey(page: UInt32, usage: UInt32, down: UInt8, shift: Bool) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard sockFd >= 0 else { return }
        let kLeftShiftUsage: UInt32 = 0xE1
        if down == 2 {
            if shift { sendRawIDKY(page: 0x07, usage: kLeftShiftUsage, down: 1) }
            sendRawIDKY(page: page, usage: usage, down: 1)
            usleep(12_000)
            sendRawIDKY(page: page, usage: usage, down: 0)
            if shift { sendRawIDKY(page: 0x07, usage: kLeftShiftUsage, down: 0) }
        } else {
            sendRawIDKY(page: page, usage: usage, down: UInt32(down))
        }
    }

    func sendPointer(monotonicNs: UInt64, buttons: UInt32, xNorm: Float, yNorm: Float) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard sockFd >= 0 else { return }

        var pkt = Data(capacity: 40)
        // IDTM (20 bytes): u32 'IDTM', u64 ns, u64 0
        appendLE(&pkt, Self.magicIDTM)
        appendLE(&pkt, monotonicNs)
        appendLE(&pkt, UInt64(0))
        // IDPT (20 bytes): u32 'IDPT', u32 buttons, u32 flags (bit0=absolute), f32 x, f32 y
        appendLE(&pkt, Self.magicIDPT)
        appendLE(&pkt, buttons & 0x1F)
        appendLE(&pkt, UInt32(1))
        appendLE(&pkt, xNorm.bitPattern)
        appendLE(&pkt, yNorm.bitPattern)

        pkt.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(sockFd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    func sendScroll(dx: Float, dy: Float) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard sockFd >= 0 else { return }

        var pkt = Data(capacity: 20)
        // IDCR (20 bytes): u32 'IDCR', f32 dy, f32 dx, u32 0, u32 0
        appendLE(&pkt, Self.magicIDCR)
        appendLE(&pkt, dy.bitPattern)
        appendLE(&pkt, dx.bitPattern)
        appendLE(&pkt, UInt32(0))
        appendLE(&pkt, UInt32(0))

        pkt.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(sockFd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ val: T) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func connectTCP() -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var yes: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if ok != 0 {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    private func readExact(_ fd: Int32, _ dst: UnsafeMutableRawPointer, _ count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = Darwin.recv(fd, dst.advanced(by: got), count - got, 0)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return false
            }
            got += n
        }
        return true
    }

    private func skipExact(_ fd: Int32, _ count: Int) -> Bool {
        var rem = count
        var scratch = [UInt8](repeating: 0, count: 65536)
        return scratch.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return false }
            while rem > 0 {
                let step = min(rem, buf.count)
                if !readExact(fd, base, step) { return false }
                rem -= step
            }
            return true
        }
    }

    private func runLoop(onFrame: @escaping (CVPixelBuffer, UInt64) -> Void) {
        var hdr = [UInt32](repeating: 0, count: 4)
        while running {
            let fd = connectTCP()
            if fd < 0 {
                usleep(300_000)
                continue
            }
            writeLock.lock()
            sockFd = fd
            // Opt into hardware cursor plane ('IDCU', 1) so native macOS cursor appears when mouse/trackpad is active
            var optIn = Data(capacity: 20)
            appendLE(&optIn, Self.magicIDCU)
            appendLE(&optIn, UInt32(1))
            appendLE(&optIn, UInt32(0))
            appendLE(&optIn, UInt32(0))
            appendLE(&optIn, UInt32(0))
            optIn.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    _ = Darwin.send(fd, base, raw.count, 0)
                }
            }
            writeLock.unlock()
            print("[PanelLink] Connected to ikernel panel \(host):\(port) (cursor plane enabled)")

            while running {
                let ok = hdr.withUnsafeMutableBytes { readExact(fd, $0.baseAddress!, 16) }
                if !ok { break }
                let magic = UInt32(littleEndian: hdr[0])
                let w = Int(UInt32(littleEndian: hdr[1]))
                let h = Int(UInt32(littleEndian: hdr[2]))

                if magic == Self.magicIDSH && w > 0 && h > 0 && w <= 8192 && h <= 8192, let shm = shmBase {
                    let slot = Int(UInt32(littleEndian: hdr[3]) & 1)
                    lastShmSlot = slot
                    lastShmW = w
                    lastShmH = h
                    emitShmFrame(shm: shm, slot: slot, w: w, h: h, onFrame: onFrame)
                } else if magic == Self.magicIDFB && w > 0 && h > 0 && w <= 8192 && h <= 8192 {
                    let frameBytes = w * h * 4
                    var pb: CVPixelBuffer?
                    let attrs: [CFString: Any] = [
                        kCVPixelBufferIOSurfacePropertiesKey: [:]
                    ]
                    let rc = CVPixelBufferCreate(
                        kCFAllocatorDefault, w, h,
                        kCVPixelFormatType_32BGRA,
                        attrs as CFDictionary,
                        &pb
                    )
                    if rc == kCVReturnSuccess, let pixelBuf = pb {
                        CVPixelBufferLockBaseAddress(pixelBuf, [])
                        let stride = CVPixelBufferGetBytesPerRow(pixelBuf)
                        var readOk = true
                        if let base = CVPixelBufferGetBaseAddress(pixelBuf) {
                            if stride == w * 4 {
                                readOk = readExact(fd, base, frameBytes)
                            } else {
                                for row in 0..<h {
                                    if !readExact(fd, base.advanced(by: row * stride), w * 4) {
                                        readOk = false
                                        break
                                    }
                                }
                            }
                            if readOk {
                                var buf = vImage_Buffer(
                                    data: base,
                                    height: vImagePixelCount(h),
                                    width: vImagePixelCount(w),
                                    rowBytes: stride
                                )
                                let permuteMap: [UInt8] = [2, 1, 0, 3]
                                vImagePermuteChannels_ARGB8888(&buf, &buf, permuteMap, vImage_Flags(kvImageNoFlags))
                            }
                        } else {
                            readOk = false
                        }
                        CVPixelBufferUnlockBaseAddress(pixelBuf, [])
                        if !readOk { break }
                        let tsUs = UInt64(DispatchTime.now().uptimeNanoseconds / 1000)
                        onFrame(pixelBuf, tsUs)
                    } else {
                        if !skipExact(fd, frameBytes) { break }
                    }
                } else if magic == Self.magicIDCB && w > 0 && h > 0 && w <= 512 && h <= 512 {
                    var buf = [UInt8](repeating: 0, count: w * h * 4)
                    let okCur = buf.withUnsafeMutableBytes { readExact(fd, $0.baseAddress!, w * h * 4) }
                    if !okCur { break }
                    cursorW = w
                    cursorH = h
                    cursorRGBA = buf
                } else if magic == Self.magicIDCB && w > 0 && h > 0 {
                    if !skipExact(fd, w * h * 4) { break }
                } else if magic == Self.magicIDCP {
                    let h0 = UInt32(littleEndian: hdr[1])
                    let h1 = UInt32(littleEndian: hdr[2])
                    let h2 = UInt32(littleEndian: hdr[3])
                    cursorX = Int(Int16(bitPattern: UInt16(h0 & 0xFFFF)))
                    cursorY = Int(Int16(bitPattern: UInt16(h0 >> 16)))
                    cursorDstW = Int(h1 & 0xFFFF)
                    cursorDstH = Int(h1 >> 16)
                    cursorVisible = (h2 & 0x8000_0000) != 0
                    if let shm = shmBase, lastShmSlot >= 0, lastShmW > 0, lastShmH > 0 {
                        emitShmFrame(shm: shm, slot: lastShmSlot, w: lastShmW, h: lastShmH, onFrame: onFrame)
                    }
                } else if magic == Self.magicIDCX {
                    if !skipExact(fd, 36) { break }
                }
                // All other 16-byte headers (IDPW, IDSR, IDTS, IDKL, etc.) have no payload
            }

            writeLock.lock()
            if sockFd == fd { sockFd = -1 }
            writeLock.unlock()
            Darwin.close(fd)
            print("[PanelLink] Disconnected from \(host):\(port), retrying...")
            usleep(300_000)
        }
    }

    private func emitShmFrame(
        shm: UnsafeMutableRawPointer,
        slot: Int,
        w: Int,
        h: Int,
        onFrame: @escaping (CVPixelBuffer, UInt64) -> Void
    ) {
        let srcPtr = shm.advanced(by: slot * 32 * 1024 * 1024)
        let tsUs = UInt64(DispatchTime.now().uptimeNanoseconds / 1000)

        // Fast path: zero-copy directly over NVDIMM when no hardware cursor is visible
        if !cursorVisible || cursorRGBA.isEmpty || cursorW <= 0 || cursorH <= 0 {
            var pb: CVPixelBuffer?
            let rc = CVPixelBufferCreateWithBytes(
                kCFAllocatorDefault,
                w,
                h,
                kCVPixelFormatType_32BGRA,
                srcPtr,
                w * 4,
                nil,
                nil,
                nil,
                &pb
            )
            if rc == kCVReturnSuccess, let pixelBuf = pb {
                onFrame(pixelBuf, tsUs)
            }
            return
        }

        // Hardware cursor active: copy frame into reusable BGRA buffer & alpha-blend native macOS cursor
        if cursorCompositePB == nil || cursorCompositeW != w || cursorCompositeH != h {
            var pb: CVPixelBuffer?
            let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
            if CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess {
                cursorCompositePB = pb
                cursorCompositeW = w
                cursorCompositeH = h
            }
        }
        guard let pb = cursorCompositePB else { return }

        CVPixelBufferLockBaseAddress(pb, [])
        if let dstBase = CVPixelBufferGetBaseAddress(pb) {
            let dstStride = CVPixelBufferGetBytesPerRow(pb)
            let rowBytes = w * 4
            if dstStride == rowBytes {
                memcpy(dstBase, srcPtr, rowBytes * h)
            } else {
                for r in 0..<h {
                    memcpy(dstBase.advanced(by: r * dstStride), srcPtr.advanced(by: r * rowBytes), rowBytes)
                }
            }
            let drawW = cursorDstW > 0 ? cursorDstW : cursorW
            let drawH = cursorDstH > 0 ? cursorDstH : cursorH
            let dstBytes = dstBase.assumingMemoryBound(to: UInt8.self)
            for dy in 0..<drawH {
                let py = cursorY + dy
                if py < 0 || py >= h { continue }
                let sy = (dy * cursorH) / drawH
                for dx in 0..<drawW {
                    let px = cursorX + dx
                    if px < 0 || px >= w { continue }
                    let sx = (dx * cursorW) / drawW
                    let sIdx = (sy * cursorW + sx) * 4
                    let sr = Int(cursorRGBA[sIdx])
                    let sg = Int(cursorRGBA[sIdx + 1])
                    let sb = Int(cursorRGBA[sIdx + 2])
                    let sa = Int(cursorRGBA[sIdx + 3])
                    if sa == 0 { continue }
                    let dIdx = py * dstStride + px * 4
                    if sa == 255 {
                        dstBytes[dIdx] = UInt8(sb)
                        dstBytes[dIdx + 1] = UInt8(sg)
                        dstBytes[dIdx + 2] = UInt8(sr)
                        dstBytes[dIdx + 3] = 255
                    } else {
                        let invA = 255 - sa
                        dstBytes[dIdx] = UInt8(min(255, sb + (Int(dstBytes[dIdx]) * invA) / 255))
                        dstBytes[dIdx + 1] = UInt8(min(255, sg + (Int(dstBytes[dIdx + 1]) * invA) / 255))
                        dstBytes[dIdx + 2] = UInt8(min(255, sr + (Int(dstBytes[dIdx + 2]) * invA) / 255))
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        onFrame(pb, tsUs)
    }
}
