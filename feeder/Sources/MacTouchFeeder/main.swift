import Foundation
import Darwin
import CoreVideo

setbuf(stdout, nil)
setbuf(stderr, nil)

let args = CommandLine.arguments
var configPath = "./config/example.toml"
var selfTest = false
var panelHost = "127.0.0.1"
var panelPort: UInt16 = 27042
var tabletHostOverride: String? = nil
var shmScanoutPath: String? = ProcessInfo.processInfo.environment["MACTOUCH_GPU_SHM"]

var i = 1
while i < args.count {
    switch args[i] {
    case "--config" where i + 1 < args.count:
        configPath = args[i + 1]; i += 2
    case "--panel-host" where i + 1 < args.count:
        panelHost = args[i + 1]; i += 2
    case "--panel-port" where i + 1 < args.count:
        panelPort = UInt16(args[i + 1]) ?? 27042; i += 2
    case "--tablet-host" where i + 1 < args.count:
        tabletHostOverride = args[i + 1]; i += 2
    case "--shm-scanout" where i + 1 < args.count:
        shmScanoutPath = args[i + 1]; i += 2
    case "--self-test":
        selfTest = true; i += 1
    default:
        i += 1
    }
}

do {
    let cfg = try FeederConfig.load(path: configPath)
    let dstHost = tabletHostOverride ?? cfg.tabletHost
    let isHevc = (cfg.codec.lowercased() != "h264")
    print("[mac-touch-feeder] Loaded config: \(cfg.width)x\(cfg.height)@\(cfg.fps) codec=\(cfg.codec) udp=\(dstHost):\(cfg.videoPort) panel=\(panelHost):\(panelPort)")

    if selfTest {
        let encoder = try VideoEncoder(config: cfg) { _, _, _ in }
        let injector = InputInjector(config: cfg)
        let mapped = injector.map(0.25, 0.75)
        print("[mac-touch-feeder] VideoToolbox session initialized; sample map(0.25,0.75)=\(mapped)")
        encoder.invalidate()
        print("[mac-touch-feeder] Self-test PASSED.")
        exit(0)
    }

    let sender = UdpSender(host: dstHost, port: cfg.videoPort, mtuPayload: cfg.mtuPayloadBytes)
    let injector = InputInjector(config: cfg)
    let panelSource = PanelLinkFrameSource(host: panelHost, port: panelPort, shmPath: shmScanoutPath)

    var statFrames: UInt64 = 0
    var statBytes: UInt64 = 0
    var statEncUsSum: UInt64 = 0
    var lastLogNs = DispatchTime.now().uptimeNanoseconds

    let frameCacheLock = NSLock()
    var lastPixelBuffer: CVPixelBuffer? = nil
    var forceNextKey = false

    let handleTouch: (TouchFrame) -> Void = { frame in
        let tsNs = frame.timestampUs &* 1000
        for p in frame.pointers {
            let (mx, my) = injector.map(p.normX, p.normY)
            panelSource.sendTouch(monotonicNs: tsNs, finger: UInt32(p.slot), phase: UInt32(p.phase), xNorm: mx, yNorm: my)
        }
    }
    let handleKey: (KeyEvent) -> Void = { key in
        panelSource.sendKey(page: key.hidPage, usage: key.hidUsage, down: key.down, shift: (key.modifiers & 1) != 0)
    }
    let handlePointer: (PointerEvent) -> Void = { ptr in
        if ptr.kind == 0 {
            let (mx, my) = injector.map(ptr.x, ptr.y)
            panelSource.sendPointer(monotonicNs: ptr.timestampUs &* 1000, buttons: UInt32(ptr.buttons), xNorm: mx, yNorm: my)
        } else if ptr.kind == 1 {
            panelSource.sendScroll(dx: ptr.x, dy: ptr.y)
        }
    }

    var tcpServer: TcpStreamServer? = nil
    let encoder = try VideoEncoder(config: cfg) { nalData, isKey, captureTsUs in
        let encDoneUs = DispatchTime.now().uptimeNanoseconds / 1000
        let encUs = encDoneUs >= captureTsUs ? (encDoneUs - captureTsUs) : 0
        tcpServer?.sendFrame(nalData, isKeyframe: isKey, isHevc: isHevc, captureTsUs: captureTsUs)
        if dstHost != "127.0.0.1" {
            sender.sendFrame(nalData, isKeyframe: isKey, isHevc: isHevc, captureTsUs: captureTsUs)
        }
        statFrames += 1
        statBytes += UInt64(nalData.count)
        statEncUsSum += encUs

        let nowNs = DispatchTime.now().uptimeNanoseconds
        if nowNs - lastLogNs >= 2_000_000_000 {
            let dtSec = Double(nowNs - lastLogNs) / 1e9
            let fps = Double(statFrames) / dtSec
            let mbps = (Double(statBytes) * 8.0 / 1e6) / dtSec
            let avgEncMs = statFrames > 0 ? (Double(statEncUsSum) / Double(statFrames) / 1000.0) : 0.0
            print(String(format: "[mac-touch-feeder] stats: %.1f fps | %.2f Mbps | avg_enc=%.2f ms | key=%@", fps, mbps, avgEncMs, isKey ? "Y" : "N"))
            fflush(stdout)
            statFrames = 0
            statBytes = 0
            statEncUsSum = 0
            lastLogNs = nowNs
        }
    }

    let server = TcpStreamServer(
        port: cfg.videoPort,
        onTouch: handleTouch,
        onKey: handleKey,
        onPointer: handlePointer,
        onClientConnected: {
            frameCacheLock.lock()
            forceNextKey = true
            let cached = lastPixelBuffer
            frameCacheLock.unlock()
            if let pb = cached {
                let tsUs = UInt64(DispatchTime.now().uptimeNanoseconds / 1000)
                encoder.encode(pixelBuffer: pb, captureTsUs: tsUs, forceKeyframe: true)
            }
        }
    )
    try server.start()
    tcpServer = server

    let touchRx = TouchReceiver(port: cfg.touchPort, onFrame: handleTouch, onKey: handleKey, onPointer: handlePointer)
    try touchRx.start()

    try panelSource.start { pb, tsUs in
        frameCacheLock.lock()
        lastPixelBuffer = pb
        let forceKey = forceNextKey
        forceNextKey = false
        frameCacheLock.unlock()
        encoder.encode(pixelBuffer: pb, captureTsUs: tsUs, forceKeyframe: forceKey)
    }

    dispatchMain()
} catch {
    fputs("[mac-touch-feeder] ERROR: \(error)\n", stderr)
    exit(1)
}
