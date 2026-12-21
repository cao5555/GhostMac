import AppKit
import Foundation
import Metal
import QuartzCore
import Darwin

// MARK: - macOS Virtual KeyCode -> USB HID Usage (Page 0x07)

private let macKeyCodeToHID: [UInt16: UInt32] = [
    0x00: 0x04, // A
    0x0B: 0x05, // B
    0x08: 0x06, // C
    0x02: 0x07, // D
    0x0E: 0x08, // E
    0x03: 0x09, // F
    0x05: 0x0A, // G
    0x04: 0x0B, // H
    0x22: 0x0C, // I
    0x26: 0x0D, // J
    0x28: 0x0E, // K
    0x25: 0x0F, // L
    0x2E: 0x10, // M
    0x2D: 0x11, // N
    0x1F: 0x12, // O
    0x23: 0x13, // P
    0x0C: 0x14, // Q
    0x0F: 0x15, // R
    0x01: 0x16, // S
    0x11: 0x17, // T
    0x20: 0x18, // U
    0x09: 0x19, // V
    0x0D: 0x1A, // W
    0x07: 0x1B, // X
    0x10: 0x1C, // Y
    0x06: 0x1D, // Z
    0x12: 0x1E, // 1
    0x13: 0x1F, // 2
    0x14: 0x20, // 3
    0x15: 0x21, // 4
    0x17: 0x22, // 5
    0x16: 0x23, // 6
    0x1A: 0x24, // 7
    0x1C: 0x25, // 8
    0x19: 0x26, // 9
    0x1D: 0x27, // 0
    0x24: 0x28, // Return
    0x35: 0x29, // Escape
    0x33: 0x2A, // Backspace (Delete)
    0x30: 0x2B, // Tab
    0x31: 0x2C, // Space
    0x1B: 0x2D, // -
    0x18: 0x2E, // =
    0x21: 0x2F, // [
    0x1E: 0x30, // ]
    0x2A: 0x31, // backslash
    0x29: 0x33, // ;
    0x27: 0x34, // '
    0x32: 0x35, // `
    0x2B: 0x36, // ,
    0x2F: 0x37, // .
    0x2C: 0x38, // /
    0x39: 0x39, // Caps Lock
    0x7A: 0x3A, // F1
    0x78: 0x3B, // F2
    0x63: 0x3C, // F3
    0x76: 0x3D, // F4
    0x60: 0x3E, // F5
    0x61: 0x3F, // F6
    0x62: 0x40, // F7
    0x64: 0x41, // F8
    0x65: 0x42, // F9
    0x6D: 0x43, // F10
    0x67: 0x44, // F11
    0x6F: 0x45, // F12
    0x73: 0x4A, // Home
    0x74: 0x4B, // Page Up
    0x75: 0x4C, // Forward Delete
    0x77: 0x4D, // End
    0x79: 0x4E, // Page Down
    0x7C: 0x4F, // Right Arrow
    0x7B: 0x50, // Left Arrow
    0x7D: 0x51, // Down Arrow
    0x7E: 0x52, // Up Arrow
    0x3B: 0xE0, // Left Control
    0x38: 0xE1, // Left Shift
    0x3A: 0xE2, // Left Option
    0x37: 0xE3, // Left Command
    0x3E: 0xE4, // Right Control
    0x3C: 0xE5, // Right Shift
    0x3D: 0xE6, // Right Option
    0x36: 0xE7  // Right Command
]

// MARK: - PanelLink Client (Zero-Copy NVDIMM Scanout + Cursor Plane + HID Input)

final class GhostMacPanelClient {
    private let host: String
    private let port: UInt16
    private var shmBase: UnsafeMutableRawPointer? = nil
    private let shmSize = 64 * 1024 * 1024

    private var running = false
    private var sockFd: Int32 = -1
    private let writeLock = NSLock()
    private var thread: Thread?

    private static let magicIDFB: UInt32 = 0x42464449 // "IDFB"
    private static let magicIDSH: UInt32 = 0x48534449 // "IDSH"
    private static let magicIDCB: UInt32 = 0x42434449 // "IDCB"
    private static let magicIDCP: UInt32 = 0x50434449 // "IDCP"
    private static let magicIDCU: UInt32 = 0x55434449 // "IDCU"
    private static let magicIDCX: UInt32 = 0x58434449 // "IDCX"
    private static let magicIDPT: UInt32 = 0x54504449 // "IDPT"
    private static let magicIDCR: UInt32 = 0x52434449 // "IDCR"
    private static let magicIDTM: UInt32 = 0x4D544449 // "IDTM"
    private static let magicIDKY: UInt32 = 0x594B4449 // "IDKY"

    var onScanoutFrame: ((UnsafeRawPointer, Int, Int) -> Void)?
    var onCursorImage: (([UInt8], Int, Int) -> Void)?
    var onCursorPos: ((Int, Int, Int, Int, Bool) -> Void)?
    var onConnectionState: ((Bool) -> Void)?

    init(host: String, port: UInt16, shmPath: String?) {
        self.host = host
        self.port = port
        if let path = shmPath, !path.isEmpty {
            let fd = Darwin.open(path, O_RDONLY)
            if fd >= 0 {
                let p = Darwin.mmap(nil, shmSize, PROT_READ, MAP_SHARED, fd, off_t(192 * 1024 * 1024))
                Darwin.close(fd)
                if p != MAP_FAILED, let ptr = p {
                    self.shmBase = ptr
                    print("[GhostMacWindow] Mapped zero-copy NVDIMM scanout: \(path) @192MiB")
                }
            }
        }
    }

    deinit {
        stop()
        if let ptr = shmBase {
            Darwin.munmap(ptr, shmSize)
        }
    }

    func start() {
        running = true
        let t = Thread { [weak self] in self?.runLoop() }
        t.name = "ghostmac-window.panel-link"
        t.start()
        thread = t
    }

    func stop() {
        running = false
        writeLock.lock()
        if sockFd >= 0 {
            Darwin.shutdown(sockFd, SHUT_RDWR)
            Darwin.close(sockFd)
            sockFd = -1
        }
        writeLock.unlock()
    }

    func sendPointer(buttons: UInt32, xNorm: Float, yNorm: Float) {
        let tsNs = DispatchTime.now().uptimeNanoseconds
        var pkt = Data(capacity: 40)
        appendLE(&pkt, Self.magicIDTM)
        appendLE(&pkt, tsNs)
        appendLE(&pkt, UInt64(0))
        appendLE(&pkt, Self.magicIDPT)
        appendLE(&pkt, buttons & 0x1F)
        appendLE(&pkt, UInt32(1)) // absolute
        appendLE(&pkt, xNorm.bitPattern)
        appendLE(&pkt, yNorm.bitPattern)
        sendRaw(pkt)
    }

    func sendScroll(dx: Float, dy: Float) {
        var pkt = Data(capacity: 20)
        appendLE(&pkt, Self.magicIDCR)
        appendLE(&pkt, dy.bitPattern)
        appendLE(&pkt, dx.bitPattern)
        appendLE(&pkt, UInt32(0))
        appendLE(&pkt, UInt32(0))
        sendRaw(pkt)
    }

    func sendKey(usage: UInt32, down: Bool) {
        var pkt = Data(capacity: 20)
        appendLE(&pkt, Self.magicIDKY)
        appendLE(&pkt, UInt32(0x07))
        appendLE(&pkt, usage)
        appendLE(&pkt, UInt32(down ? 1 : 0))
        appendLE(&pkt, UInt32(0))
        sendRaw(pkt)
    }

    private func sendRaw(_ data: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard sockFd >= 0 else { return }
        data.withUnsafeBytes { raw in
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

    private func runLoop() {
        var hdr = [UInt32](repeating: 0, count: 4)
        var fbScratch: [UInt8] = []
        while running {
            let fd = connectTCP()
            if fd < 0 {
                usleep(300_000)
                continue
            }
            writeLock.lock()
            sockFd = fd
            var optIn = Data(capacity: 20)
            appendLE(&optIn, Self.magicIDCU)
            appendLE(&optIn, UInt32(1))
            appendLE(&optIn, UInt32(0))
            appendLE(&optIn, UInt32(0))
            appendLE(&optIn, UInt32(0))
            optIn.withUnsafeBytes { raw in
                if let base = raw.baseAddress { _ = Darwin.send(fd, base, raw.count, 0) }
            }
            writeLock.unlock()
            onConnectionState?(true)

            while running {
                let ok = hdr.withUnsafeMutableBytes { readExact(fd, $0.baseAddress!, 16) }
                if !ok { break }
                let magic = UInt32(littleEndian: hdr[0])
                let w = Int(UInt32(littleEndian: hdr[1]))
                let h = Int(UInt32(littleEndian: hdr[2]))

                if magic == Self.magicIDSH && w > 0 && h > 0 && w <= 8192 && h <= 8192, let shm = shmBase {
                    let slot = Int(UInt32(littleEndian: hdr[3]) & 1)
                    let srcPtr = shm.advanced(by: slot * 32 * 1024 * 1024)
                    onScanoutFrame?(srcPtr, w, h)
                } else if magic == Self.magicIDFB && w > 0 && h > 0 && w <= 8192 && h <= 8192 {
                    let nbytes = w * h * 4
                    if fbScratch.count != nbytes { fbScratch = [UInt8](repeating: 0, count: nbytes) }
                    let okFb = fbScratch.withUnsafeMutableBytes { readExact(fd, $0.baseAddress!, nbytes) }
                    if !okFb { break }
                    // Fallback IDFB is RGBA; swap R/B to BGRA in-place
                    var i = 0
                    while i < nbytes {
                        let r = fbScratch[i]
                        fbScratch[i] = fbScratch[i + 2]
                        fbScratch[i + 2] = r
                        i += 4
                    }
                    fbScratch.withUnsafeBytes { raw in
                        if let base = raw.baseAddress { onScanoutFrame?(base, w, h) }
                    }
                } else if magic == Self.magicIDCB && w > 0 && h > 0 && w <= 512 && h <= 512 {
                    var buf = [UInt8](repeating: 0, count: w * h * 4)
                    let okCur = buf.withUnsafeMutableBytes { readExact(fd, $0.baseAddress!, w * h * 4) }
                    if !okCur { break }
                    onCursorImage?(buf, w, h)
                } else if magic == Self.magicIDCB && w > 0 && h > 0 {
                    if !skipExact(fd, w * h * 4) { break }
                } else if magic == Self.magicIDCP {
                    let h0 = UInt32(littleEndian: hdr[1])
                    let h1 = UInt32(littleEndian: hdr[2])
                    let h2 = UInt32(littleEndian: hdr[3])
                    let cx = Int(Int16(bitPattern: UInt16(h0 & 0xFFFF)))
                    let cy = Int(Int16(bitPattern: UInt16(h0 >> 16)))
                    let cw = Int(h1 & 0xFFFF)
                    let ch = Int(h1 >> 16)
                    let visible = (h2 & 0x8000_0000) != 0
                    onCursorPos?(cx, cy, cw, ch, visible)
                } else if magic == Self.magicIDCX {
                    if !skipExact(fd, 36) { break }
                }
            }

            writeLock.lock()
            if sockFd == fd { sockFd = -1 }
            writeLock.unlock()
            Darwin.close(fd)
            onConnectionState?(false)
            usleep(300_000)
        }
    }
}

// MARK: - Zero-Copy Metal Renderer View (Single-Pass Scanout + Hardware Cursor)

private let metalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct CursorUniforms {
    float4 rect; // (x0, y0, x1, y1) in normalized [0..1] top-left coords
};

vertex VertexOut fullscreen_vs(uint vid [[vertex_id]]) {
    const float2 pos[4] = { {-1,-1}, {1,-1}, {-1,1}, {1,1} };
    const float2 uv[4]  = { {0,1}, {1,1}, {0,0}, {1,0} };
    VertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

vertex VertexOut cursor_vs(uint vid [[vertex_id]], constant CursorUniforms &u [[buffer(0)]]) {
    float2 uv[4] = { {0,1}, {1,1}, {0,0}, {1,0} };
    float x = (vid == 0 || vid == 2) ? u.rect.x : u.rect.z;
    float y = (vid == 2 || vid == 3) ? u.rect.y : u.rect.w;
    VertexOut out;
    out.position = float4(x * 2.0 - 1.0, 1.0 - y * 2.0, 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

fragment float4 sample_fs(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return tex.sample(s, in.uv);
}
"""

final class GhostMacMetalView: NSView {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let bgPipeline: MTLRenderPipelineState
    private let curPipeline: MTLRenderPipelineState
    private let metalLayer = CAMetalLayer()

    private let renderLock = NSLock()
    private var scanoutTex: MTLTexture?
    private var scanoutW: Int = 2560
    private var scanoutH: Int = 1708
    private var cursorTex: MTLTexture?
    private var cursorRect = SIMD4<Float>(0, 0, 0, 0)
    private var cursorVisible = false
    private var buttonMask: UInt32 = 0
    private var prevModifiers: NSEvent.ModifierFlags = []
    private var hostCursorHidden = false

    weak var client: GhostMacPanelClient?

    override init(frame frameRect: NSRect) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else {
            fatalError("Metal device unavailable")
        }
        self.device = dev
        self.queue = q

        let lib = try! dev.makeLibrary(source: metalShaderSource, options: nil)
        let bgDesc = MTLRenderPipelineDescriptor()
        bgDesc.vertexFunction = lib.makeFunction(name: "fullscreen_vs")
        bgDesc.fragmentFunction = lib.makeFunction(name: "sample_fs")
        bgDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.bgPipeline = try! dev.makeRenderPipelineState(descriptor: bgDesc)

        let curDesc = MTLRenderPipelineDescriptor()
        curDesc.vertexFunction = lib.makeFunction(name: "cursor_vs")
        curDesc.fragmentFunction = lib.makeFunction(name: "sample_fs")
        curDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        curDesc.colorAttachments[0].isBlendingEnabled = true
        curDesc.colorAttachments[0].rgbBlendOperation = .add
        curDesc.colorAttachments[0].alphaBlendOperation = .add
        curDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        curDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        curDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        curDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.curPipeline = try! dev.makeRenderPipelineState(descriptor: curDesc)

        super.init(frame: frameRect)
        wantsLayer = true
        metalLayer.device = dev
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        layer = metalLayer
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        renderNow()
    }

    func updateScanout(ptr: UnsafeRawPointer, width: Int, height: Int) {
        renderLock.lock()
        if scanoutTex == nil || scanoutTex!.width != width || scanoutTex!.height != height {
            let td = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
            )
            td.usage = [.shaderRead]
            scanoutTex = device.makeTexture(descriptor: td)
            scanoutW = width
            scanoutH = height
        }
        scanoutTex?.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: ptr,
            bytesPerRow: width * 4
        )
        renderLock.unlock()
        renderNow()
    }

    func updateCursorImage(rgba: [UInt8], width: Int, height: Int) {
        renderLock.lock()
        if cursorTex == nil || cursorTex!.width != width || cursorTex!.height != height {
            let td = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
            )
            td.usage = [.shaderRead]
            cursorTex = device.makeTexture(descriptor: td)
        }
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                cursorTex?.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4
                )
            }
        }
        renderLock.unlock()
    }

    func updateCursorPos(x: Int, y: Int, w: Int, h: Int, visible: Bool) {
        renderLock.lock()
        cursorVisible = visible
        if visible && scanoutW > 0 && scanoutH > 0 {
            let dw = w > 0 ? w : (cursorTex?.width ?? 32)
            let dh = h > 0 ? h : (cursorTex?.height ?? 32)
            cursorRect = SIMD4<Float>(
                Float(x) / Float(scanoutW),
                Float(y) / Float(scanoutH),
                Float(x + dw) / Float(scanoutW),
                Float(y + dh) / Float(scanoutH)
            )
        }
        renderLock.unlock()
        renderNow()
    }

    private func renderNow() {
        renderLock.lock()
        guard let tex = scanoutTex else { renderLock.unlock(); return }
        let curT = cursorTex
        let curVis = cursorVisible
        let curR = cursorRect
        renderLock.unlock()

        autoreleasepool {
            guard let drawable = metalLayer.nextDrawable(),
                  let cmd = queue.makeCommandBuffer() else { return }
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = drawable.texture
            rpd.colorAttachments[0].loadAction = .dontCare
            rpd.colorAttachments[0].storeAction = .store

            guard let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return }
            enc.setRenderPipelineState(bgPipeline)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            if curVis, let ct = curT {
                var u = curR
                enc.setRenderPipelineState(curPipeline)
                enc.setVertexBytes(&u, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                enc.setFragmentTexture(ct, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            enc.endEncoding()
            cmd.present(drawable)
            cmd.commit()
        }
    }

    // MARK: - Native Mouse, Scroll & Keyboard Forwarding

    private func normCoords(for event: NSEvent) -> (Float, Float) {
        let pt = convert(event.locationInWindow, from: nil)
        let w = max(1.0, Float(bounds.width))
        let h = max(1.0, Float(bounds.height))
        let nx = max(0.0, min(1.0, Float(pt.x) / w))
        let ny = max(0.0, min(1.0, 1.0 - Float(pt.y) / h))
        return (nx, ny)
    }

    private func sendPointerEvent(_ event: NSEvent) {
        let (nx, ny) = normCoords(for: event)
        client?.sendPointer(buttons: buttonMask, xNorm: nx, yNorm: ny)
    }

    override func mouseEntered(with event: NSEvent) {
        if !hostCursorHidden { NSCursor.hide(); hostCursorHidden = true }
        sendPointerEvent(event)
    }

    override func mouseExited(with event: NSEvent) {
        if hostCursorHidden { NSCursor.unhide(); hostCursorHidden = false }
    }

    override func mouseMoved(with event: NSEvent) { sendPointerEvent(event) }
    override func mouseDragged(with event: NSEvent) { sendPointerEvent(event) }
    override func rightMouseDragged(with event: NSEvent) { sendPointerEvent(event) }
    override func otherMouseDragged(with event: NSEvent) { sendPointerEvent(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        buttonMask |= 1
        sendPointerEvent(event)
    }
    override func mouseUp(with event: NSEvent) {
        buttonMask &= ~1
        sendPointerEvent(event)
    }
    override func rightMouseDown(with event: NSEvent) {
        buttonMask |= 2
        sendPointerEvent(event)
    }
    override func rightMouseUp(with event: NSEvent) {
        buttonMask &= ~2
        sendPointerEvent(event)
    }
    override func otherMouseDown(with event: NSEvent) {
        buttonMask |= 4
        sendPointerEvent(event)
    }
    override func otherMouseUp(with event: NSEvent) {
        buttonMask &= ~4
        sendPointerEvent(event)
    }

    override func scrollWheel(with event: NSEvent) {
        let scale: Float = event.hasPreciseScrollingDeltas ? 0.5 : 8.0
        client?.sendScroll(
            dx: Float(event.scrollingDeltaX) * scale,
            dy: Float(event.scrollingDeltaY) * scale
        )
    }

    override func keyDown(with event: NSEvent) {
        if let usage = macKeyCodeToHID[event.keyCode] {
            client?.sendKey(usage: usage, down: true)
        }
    }

    override func keyUp(with event: NSEvent) {
        if let usage = macKeyCodeToHID[event.keyCode] {
            client?.sendKey(usage: usage, down: false)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        let cur = event.modifierFlags
        let map: [(NSEvent.ModifierFlags, UInt32)] = [
            (.control, 0xE0),
            (.shift,   0xE1),
            (.option,  0xE2),
            (.command, 0xE3),
            (.capsLock, 0x39)
        ]
        for (flag, usage) in map {
            let wasOn = prevModifiers.contains(flag)
            let isOn = cur.contains(flag)
            if wasOn != isOn {
                client?.sendKey(usage: usage, down: isOn)
            }
        }
        prevModifiers = cur
    }
}

// MARK: - App Entry

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var metalView: GhostMacMetalView!
    private var client: GhostMacPanelClient!
    private let panelHost: String
    private let panelPort: UInt16
    private let shmPath: String?
    private let titleText: String
    private let panelWidth: Int
    private let panelHeight: Int

    init(panelHost: String, panelPort: UInt16, shmPath: String?, title: String, panelWidth: Int, panelHeight: Int) {
        self.panelHost = panelHost
        self.panelPort = panelPort
        self.shmPath = shmPath
        self.titleText = title
        self.panelWidth = panelWidth
        self.panelHeight = panelHeight
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let winW = 1280.0
        let winH = (winW * Double(panelHeight) / Double(max(1, panelWidth))).rounded()
        let rect = NSRect(x: 0, y: 0, width: winW, height: winH)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "\(titleText) — Connecting..."
        window.contentAspectRatio = NSSize(width: panelWidth, height: panelHeight)
        window.center()
        window.delegate = self

        metalView = GhostMacMetalView(frame: rect)
        window.contentView = metalView

        client = GhostMacPanelClient(host: panelHost, port: panelPort, shmPath: shmPath)
        metalView.client = client
        client.onScanoutFrame = { [weak self] ptr, w, h in
            self?.metalView.updateScanout(ptr: ptr, width: w, height: h)
        }
        client.onCursorImage = { [weak self] rgba, w, h in
            self?.metalView.updateCursorImage(rgba: rgba, width: w, height: h)
        }
        client.onCursorPos = { [weak self] x, y, w, h, vis in
            self?.metalView.updateCursorPos(x: x, y: y, w: w, h: h, visible: vis)
        }
        client.onConnectionState = { [weak self] connected in
            DispatchQueue.main.async {
                guard let self else { return }
                self.window.title = connected
                    ? "\(self.titleText) — Zero-Copy Metal"
                    : "\(self.titleText) — Reconnecting..."
            }
        }
        client.start()

        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(metalView)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        client.stop()
        NSApp.terminate(nil)
    }
}

setbuf(stdout, nil)
setbuf(stderr, nil)

let args = CommandLine.arguments
var panelHost = "127.0.0.1"
var panelPort: UInt16 = 27042
var shmPath: String? = ProcessInfo.processInfo.environment["MACTOUCH_GPU_SHM"]
var titleText = "GhostMac (Mac17,11)"
var panelWidth = 2560
var panelHeight = 1708

var idx = 1
while idx < args.count {
    switch args[idx] {
    case "--panel-host" where idx + 1 < args.count:
        panelHost = args[idx + 1]; idx += 2
    case "--panel-port" where idx + 1 < args.count:
        panelPort = UInt16(args[idx + 1]) ?? 27042; idx += 2
    case "--shm-scanout" where idx + 1 < args.count:
        shmPath = args[idx + 1]; idx += 2
    case "--title" where idx + 1 < args.count:
        titleText = args[idx + 1]; idx += 2
    case "--panel-size" where idx + 1 < args.count:
        let parts = args[idx + 1].split(separator: "x")
        if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 {
            panelWidth = w; panelHeight = h
        }
        idx += 2
    default:
        idx += 1
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(panelHost: panelHost, panelPort: panelPort, shmPath: shmPath, title: titleText, panelWidth: panelWidth, panelHeight: panelHeight)
app.delegate = delegate
app.run()
