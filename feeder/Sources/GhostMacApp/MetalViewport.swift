import AppKit
import Darwin
import Foundation
import Metal
import QuartzCore
import SwiftUI

private let appKeyCodeToHID: [UInt16: UInt32] = [
    0x00: 0x04, 0x0B: 0x05, 0x08: 0x06, 0x02: 0x07, 0x0E: 0x08, 0x03: 0x09,
    0x05: 0x0A, 0x04: 0x0B, 0x22: 0x0C, 0x26: 0x0D, 0x28: 0x0E, 0x25: 0x0F,
    0x2E: 0x10, 0x2D: 0x11, 0x1F: 0x12, 0x23: 0x13, 0x0C: 0x14, 0x0F: 0x15,
    0x01: 0x16, 0x11: 0x17, 0x20: 0x18, 0x09: 0x19, 0x0D: 0x1A, 0x07: 0x1B,
    0x10: 0x1C, 0x06: 0x1D, 0x12: 0x1E, 0x13: 0x1F, 0x14: 0x20, 0x15: 0x21,
    0x17: 0x22, 0x16: 0x23, 0x1A: 0x24, 0x1C: 0x25, 0x19: 0x26, 0x1D: 0x27,
    0x24: 0x28, 0x35: 0x29, 0x33: 0x2A, 0x30: 0x2B, 0x31: 0x2C, 0x1B: 0x2D,
    0x18: 0x2E, 0x21: 0x2F, 0x1E: 0x30, 0x2A: 0x31, 0x29: 0x33, 0x27: 0x34,
    0x32: 0x35, 0x2B: 0x36, 0x2F: 0x37, 0x2C: 0x38, 0x39: 0x39, 0x7A: 0x3A,
    0x78: 0x3B, 0x63: 0x3C, 0x76: 0x3D, 0x60: 0x3E, 0x61: 0x3F, 0x62: 0x40,
    0x64: 0x41, 0x65: 0x42, 0x6D: 0x43, 0x67: 0x44, 0x6F: 0x45, 0x73: 0x4A,
    0x74: 0x4B, 0x75: 0x4C, 0x77: 0x4D, 0x79: 0x4E, 0x7C: 0x4F, 0x7B: 0x50,
    0x7D: 0x51, 0x7E: 0x52, 0x3B: 0xE0, 0x38: 0xE1, 0x3A: 0xE2, 0x37: 0xE3,
    0x3E: 0xE4, 0x3C: 0xE5, 0x3D: 0xE6, 0x36: 0xE7
]

private let embeddedMetalShader = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 uv; };
struct CurU { float4 rect; };
vertex VOut bg_vs(uint vid [[vertex_id]]) {
    const float2 p[4] = { {-1,-1}, {1,-1}, {-1,1}, {1,1} };
    const float2 u[4] = { {0,1}, {1,1}, {0,0}, {1,0} };
    return { float4(p[vid], 0, 1), u[vid] };
}
vertex VOut cur_vs(uint vid [[vertex_id]], constant CurU &c [[buffer(0)]]) {
    float2 u[4] = { {0,1}, {1,1}, {0,0}, {1,0} };
    float x = (vid == 0 || vid == 2) ? c.rect.x : c.rect.z;
    float y = (vid == 2 || vid == 3) ? c.rect.y : c.rect.w;
    return { float4(x * 2.0 - 1.0, 1.0 - y * 2.0, 0, 1), u[vid] };
}
fragment float4 tex_fs(VOut in [[stage_in]], texture2d<float> t [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return t.sample(s, in.uv);
}
"""

final class EmbeddedPanelLink {
    private let host: String
    private let port: UInt16
    private var shmBase: UnsafeMutableRawPointer?
    private let shmSize = 64 * 1024 * 1024
    private var running = false
    private var sockFd: Int32 = -1
    private let writeLock = NSLock()
    private var thread: Thread?

    private static let mIDFB: UInt32 = 0x42464449
    private static let mIDSH: UInt32 = 0x48534449
    private static let mIDCB: UInt32 = 0x42434449
    private static let mIDCP: UInt32 = 0x50434449
    private static let mIDCU: UInt32 = 0x55434449
    private static let mIDCX: UInt32 = 0x58434449
    private static let mIDPT: UInt32 = 0x54504449
    private static let mIDCR: UInt32 = 0x52434449
    private static let mIDTM: UInt32 = 0x4D544449
    private static let mIDKY: UInt32 = 0x594B4449

    var onFrame: ((UnsafeRawPointer, Int, Int) -> Void)?
    var onCursorImg: (([UInt8], Int, Int) -> Void)?
    var onCursorPos: ((Int, Int, Int, Int, Bool) -> Void)?

    init(host: String, port: UInt16, shmPath: String) {
        self.host = host
        self.port = port
        let fd = Darwin.open(shmPath, O_RDONLY)
        if fd >= 0 {
            let p = Darwin.mmap(nil, shmSize, PROT_READ, MAP_SHARED, fd, off_t(192 * 1024 * 1024))
            Darwin.close(fd)
            if p != MAP_FAILED, let ptr = p { shmBase = ptr }
        }
    }

    deinit {
        stop()
        if let ptr = shmBase { Darwin.munmap(ptr, shmSize) }
    }

    func start() {
        running = true
        let t = Thread { [weak self] in self?.loop() }
        t.name = "ghostmac.embedded.panel"
        t.start()
        thread = t
    }

    func stop() {
        running = false
        writeLock.lock()
        onFrame = nil
        onCursorImg = nil
        onCursorPos = nil
        if sockFd >= 0 {
            Darwin.shutdown(sockFd, SHUT_RDWR)
            Darwin.close(sockFd)
            sockFd = -1
        }
        writeLock.unlock()
    }

    func sendPointer(buttons: UInt32, x: Float, y: Float) {
        var d = Data(capacity: 40)
        put(&d, Self.mIDTM); put(&d, DispatchTime.now().uptimeNanoseconds); put(&d, UInt64(0))
        put(&d, Self.mIDPT); put(&d, buttons & 0x1F); put(&d, UInt32(1)); put(&d, x.bitPattern); put(&d, y.bitPattern)
        tx(d)
    }

    func sendScroll(dx: Float, dy: Float) {
        var d = Data(capacity: 20)
        put(&d, Self.mIDCR); put(&d, dy.bitPattern); put(&d, dx.bitPattern); put(&d, UInt32(0)); put(&d, UInt32(0))
        tx(d)
    }

    func sendKey(usage: UInt32, down: Bool) {
        var d = Data(capacity: 20)
        put(&d, Self.mIDKY); put(&d, UInt32(0x07)); put(&d, usage); put(&d, UInt32(down ? 1 : 0)); put(&d, UInt32(0))
        tx(d)
    }

    private func put<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private func tx(_ d: Data) {
        writeLock.lock(); defer { writeLock.unlock() }
        guard sockFd >= 0 else { return }
        d.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(sockFd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func rxExact(_ fd: Int32, _ dst: UnsafeMutableRawPointer, _ count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = Darwin.recv(fd, dst.advanced(by: got), count - got, 0)
            if n <= 0 { if n < 0 && errno == EINTR { continue }; return false }
            got += n
        }
        return true
    }

    private func skip(_ fd: Int32, _ count: Int) -> Bool {
        var rem = count
        var buf = [UInt8](repeating: 0, count: 65536)
        return buf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            while rem > 0 {
                let step = min(rem, raw.count)
                if !rxExact(fd, base, step) { return false }
                rem -= step
            }
            return true
        }
    }

    private func loop() {
        var hdr = [UInt32](repeating: 0, count: 4)
        var fbBuf: [UInt8] = []
        while running {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { usleep(300_000); continue }
            var yes: Int32 = 1
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            inet_pton(AF_INET, host, &addr.sin_addr)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc != 0 { Darwin.close(fd); usleep(300_000); continue }

            writeLock.lock()
            sockFd = fd
            var opt = Data(capacity: 20)
            put(&opt, Self.mIDCU); put(&opt, UInt32(1)); put(&opt, UInt32(0)); put(&opt, UInt32(0)); put(&opt, UInt32(0))
            opt.withUnsafeBytes { if let b = $0.baseAddress { _ = Darwin.send(fd, b, $0.count, 0) } }
            writeLock.unlock()

            while running {
                let ok = hdr.withUnsafeMutableBytes { rxExact(fd, $0.baseAddress!, 16) }
                if !ok { break }
                let m = UInt32(littleEndian: hdr[0])
                let w = Int(UInt32(littleEndian: hdr[1]))
                let h = Int(UInt32(littleEndian: hdr[2]))
                if m == Self.mIDSH && w > 0 && h > 0 && w <= 8192 && h <= 8192, let shm = shmBase {
                    let slot = Int(UInt32(littleEndian: hdr[3]) & 1)
                    onFrame?(shm.advanced(by: slot * 32 * 1024 * 1024), w, h)
                } else if m == Self.mIDFB && w > 0 && h > 0 && w <= 8192 && h <= 8192 {
                    let nb = w * h * 4
                    if fbBuf.count != nb { fbBuf = [UInt8](repeating: 0, count: nb) }
                    if !fbBuf.withUnsafeMutableBytes({ rxExact(fd, $0.baseAddress!, nb) }) { break }
                    var i = 0
                    while i < nb { let r = fbBuf[i]; fbBuf[i] = fbBuf[i + 2]; fbBuf[i + 2] = r; i += 4 }
                    fbBuf.withUnsafeBytes { if let b = $0.baseAddress { onFrame?(b, w, h) } }
                } else if m == Self.mIDCB && w > 0 && h > 0 && w <= 512 && h <= 512 {
                    var c = [UInt8](repeating: 0, count: w * h * 4)
                    if !c.withUnsafeMutableBytes({ rxExact(fd, $0.baseAddress!, w * h * 4) }) { break }
                    onCursorImg?(c, w, h)
                } else if m == Self.mIDCB && w > 0 && h > 0 {
                    if !skip(fd, w * h * 4) { break }
                } else if m == Self.mIDCP {
                    let h0 = UInt32(littleEndian: hdr[1])
                    let h1 = UInt32(littleEndian: hdr[2])
                    let h2 = UInt32(littleEndian: hdr[3])
                    onCursorPos?(
                        Int(Int16(bitPattern: UInt16(h0 & 0xFFFF))),
                        Int(Int16(bitPattern: UInt16(h0 >> 16))),
                        Int(h1 & 0xFFFF),
                        Int(h1 >> 16),
                        (h2 & 0x8000_0000) != 0
                    )
                } else if m == Self.mIDCX {
                    if !skip(fd, 36) { break }
                }
            }
            writeLock.lock(); if sockFd == fd { sockFd = -1 }; writeLock.unlock()
            Darwin.close(fd)
            usleep(300_000)
        }
    }
}

final class EmbeddedMetalNSView: NSView {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let bgPipe: MTLRenderPipelineState
    private let curPipe: MTLRenderPipelineState
    private let mLayer = CAMetalLayer()
    private let lock = NSLock()

    private var scanTex: MTLTexture?
    private var scanW = 2560
    private var scanH = 1708
    private var curTex: MTLTexture?
    private var curRect = SIMD4<Float>(0, 0, 0, 0)
    private var curVis = false
    private var buttons: UInt32 = 0
    private var prevMods: NSEvent.ModifierFlags = []
    private var hiddenHostCursor = false

    /// Control+Option+G toggles mouse capture between Guest VM and Host macOS.
    var isMouseCaptured = true
    /// On touch-enabled MacBooks, suppress guest pointer rendering until mouse/trackpad is used.
    var suppressCursorUntilPointer = false
    private var hasSeenPointerActivity = false
    var onMouseCaptureChanged: ((Bool) -> Void)?

    var link: EmbeddedPanelLink?
    private var isTornDown = false

    deinit {
        isTornDown = true
        if hiddenHostCursor {
            DispatchQueue.main.async { NSCursor.unhide() }
        }
    }

    func tearDown() {
        lock.lock()
        isTornDown = true
        lock.unlock()
        link?.stop()
        link = nil
        if hiddenHostCursor {
            NSCursor.unhide()
            hiddenHostCursor = false
        }
    }

    override init(frame: NSRect) {
        let dev = MTLCreateSystemDefaultDevice()!
        device = dev
        queue = dev.makeCommandQueue()!
        let lib = try! dev.makeLibrary(source: embeddedMetalShader, options: nil)
        let bd = MTLRenderPipelineDescriptor()
        bd.vertexFunction = lib.makeFunction(name: "bg_vs")
        bd.fragmentFunction = lib.makeFunction(name: "tex_fs")
        bd.colorAttachments[0].pixelFormat = .bgra8Unorm
        bgPipe = try! dev.makeRenderPipelineState(descriptor: bd)

        let cd = MTLRenderPipelineDescriptor()
        cd.vertexFunction = lib.makeFunction(name: "cur_vs")
        cd.fragmentFunction = lib.makeFunction(name: "tex_fs")
        cd.colorAttachments[0].pixelFormat = .bgra8Unorm
        cd.colorAttachments[0].isBlendingEnabled = true
        cd.colorAttachments[0].sourceRGBBlendFactor = .one
        cd.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        cd.colorAttachments[0].sourceAlphaBlendFactor = .one
        cd.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        curPipe = try! dev.makeRenderPipelineState(descriptor: cd)

        super.init(frame: frame)
        wantsLayer = true
        mLayer.device = dev
        mLayer.pixelFormat = .bgra8Unorm
        mLayer.framebufferOnly = true
        layer = mLayer
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func layout() {
        super.layout()
        let s = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        mLayer.contentsScale = s
        mLayer.drawableSize = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
        draw()
    }

    func pushFrame(_ ptr: UnsafeRawPointer, _ w: Int, _ h: Int) {
        lock.lock()
        if scanTex == nil || scanTex!.width != w || scanTex!.height != h {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            td.usage = [.shaderRead]
            scanTex = device.makeTexture(descriptor: td)
            scanW = w; scanH = h
        }
        scanTex?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ptr, bytesPerRow: w * 4)
        lock.unlock()
        draw()
    }

    func pushCursorImg(_ rgba: [UInt8], _ w: Int, _ h: Int) {
        lock.lock()
        if curTex == nil || curTex!.width != w || curTex!.height != h {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            td.usage = [.shaderRead]
            curTex = device.makeTexture(descriptor: td)
        }
        rgba.withUnsafeBytes { if let b = $0.baseAddress { curTex?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: b, bytesPerRow: w * 4) } }
        lock.unlock()
    }

    func pushCursorPos(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ vis: Bool) {
        lock.lock()
        curVis = vis
        if vis && scanW > 0 && scanH > 0 {
            let dw = w > 0 ? w : (curTex?.width ?? 32)
            let dh = h > 0 ? h : (curTex?.height ?? 32)
            curRect = SIMD4<Float>(Float(x) / Float(scanW), Float(y) / Float(scanH), Float(x + dw) / Float(scanW), Float(y + dh) / Float(scanH))
        }
        lock.unlock()
        draw()
    }

    private func draw() {
        lock.lock()
        if isTornDown { lock.unlock(); return }
        guard let t = scanTex else { lock.unlock(); return }
        let ct = curTex; let cv = curVis; let cr = curRect
        let suppress = suppressCursorUntilPointer
        let seenPtr = hasSeenPointerActivity
        lock.unlock()
        if Thread.isMainThread && window == nil { return }
        autoreleasepool {
            guard let d = mLayer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = d.texture
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
            enc.setRenderPipelineState(bgPipe)
            enc.setFragmentTexture(t, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            if cv && (!suppress || seenPtr), let c = ct {
                var u = cr
                enc.setRenderPipelineState(curPipe)
                enc.setVertexBytes(&u, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
                enc.setFragmentTexture(c, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            enc.endEncoding()
            cb.present(d)
            cb.commit()
        }
    }

    private func sendPtr(_ e: NSEvent) {
        guard isMouseCaptured else { return }
        if suppressCursorUntilPointer && !hasSeenPointerActivity {
            hasSeenPointerActivity = true
        }
        let pt = convert(e.locationInWindow, from: nil)
        let nx = max(0, min(1, Float(pt.x) / max(1, Float(bounds.width))))
        let ny = max(0, min(1, 1 - Float(pt.y) / max(1, Float(bounds.height))))
        link?.sendPointer(buttons: buttons, x: nx, y: ny)
    }

    func toggleMouseCapture() {
        isMouseCaptured.toggle()
        if isMouseCaptured {
            if !hiddenHostCursor { NSCursor.hide(); hiddenHostCursor = true }
        } else {
            if hiddenHostCursor { NSCursor.unhide(); hiddenHostCursor = false }
        }
        onMouseCaptureChanged?(isMouseCaptured)
    }

    override func mouseEntered(with e: NSEvent) {
        if isMouseCaptured && (!suppressCursorUntilPointer || hasSeenPointerActivity) {
            if !hiddenHostCursor { NSCursor.hide(); hiddenHostCursor = true }
            sendPtr(e)
        }
    }
    override func mouseExited(with e: NSEvent) { if hiddenHostCursor { NSCursor.unhide(); hiddenHostCursor = false } }
    override func mouseMoved(with e: NSEvent) {
        if isMouseCaptured && !hiddenHostCursor { NSCursor.hide(); hiddenHostCursor = true }
        sendPtr(e)
    }
    override func mouseDragged(with e: NSEvent) { sendPtr(e) }
    override func rightMouseDragged(with e: NSEvent) { sendPtr(e) }
    override func otherMouseDragged(with e: NSEvent) { sendPtr(e) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if !isMouseCaptured { return }
        buttons |= 1; sendPtr(e)
    }
    override func mouseUp(with e: NSEvent) { buttons &= ~1; sendPtr(e) }
    override func rightMouseDown(with e: NSEvent) { if !isMouseCaptured { return }; buttons |= 2; sendPtr(e) }
    override func rightMouseUp(with e: NSEvent) { buttons &= ~2; sendPtr(e) }
    override func otherMouseDown(with e: NSEvent) { if !isMouseCaptured { return }; buttons |= 4; sendPtr(e) }
    override func otherMouseUp(with e: NSEvent) { buttons &= ~4; sendPtr(e) }
    override func scrollWheel(with e: NSEvent) {
        guard isMouseCaptured else { return }
        if suppressCursorUntilPointer && !hasSeenPointerActivity { hasSeenPointerActivity = true }
        let sc: Float = e.hasPreciseScrollingDeltas ? 0.5 : 8.0
        link?.sendScroll(dx: Float(e.scrollingDeltaX) * sc, dy: Float(e.scrollingDeltaY) * sc)
    }
    override func keyDown(with e: NSEvent) {
        // Control + Option + G (keyCode 0x05): toggle Host <-> Guest mouse capture
        let mods = e.modifierFlags.intersection([.control, .option, .command, .shift])
        if e.keyCode == 0x05 && mods == [.control, .option] {
            toggleMouseCapture()
            return
        }
        if let u = appKeyCodeToHID[e.keyCode] { link?.sendKey(usage: u, down: true) }
    }
    override func keyUp(with e: NSEvent) { if let u = appKeyCodeToHID[e.keyCode] { link?.sendKey(usage: u, down: false) } }
    override func flagsChanged(with e: NSEvent) {
        let cur = e.modifierFlags
        for (f, u) in [(NSEvent.ModifierFlags.control, UInt32(0xE0)), (.shift, 0xE1), (.option, 0xE2), (.command, 0xE3), (.capsLock, 0x39)] {
            if prevMods.contains(f) != cur.contains(f) { link?.sendKey(usage: u, down: cur.contains(f)) }
        }
        prevMods = cur
    }
}

struct MetalViewportRepresentable: NSViewRepresentable {
    let host: String
    let port: UInt16
    let shmPath: String
    var suppressCursorUntilPointer: Bool = false
    var onMouseCaptureChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> EmbeddedMetalNSView {
        let view = EmbeddedMetalNSView(frame: .zero)
        view.suppressCursorUntilPointer = suppressCursorUntilPointer
        view.onMouseCaptureChanged = onMouseCaptureChanged
        let link = EmbeddedPanelLink(host: host, port: port, shmPath: shmPath)
        view.link = link
        link.onFrame = { [weak view] p, w, h in view?.pushFrame(p, w, h) }
        link.onCursorImg = { [weak view] r, w, h in view?.pushCursorImg(r, w, h) }
        link.onCursorPos = { [weak view] x, y, w, h, v in view?.pushCursorPos(x, y, w, h, v) }
        link.start()
        return view
    }

    func updateNSView(_ nsView: EmbeddedMetalNSView, context: Context) {
        nsView.suppressCursorUntilPointer = suppressCursorUntilPointer
    }

    static func dismantleNSView(_ nsView: EmbeddedMetalNSView, coordinator: ()) {
        nsView.tearDown()
    }
}
