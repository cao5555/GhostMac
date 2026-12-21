import Foundation
import Darwin

/// Full-duplex TCP_NODELAY server for USB-C `adb reverse tcp:19000 tcp:19000`.
/// - Downstream (Mac -> Tablet): 24-byte header (magic 'VMTV', ver=1, flags, rsv, seq, tsUs, payloadLen) + Annex-B HEVC frame.
/// - Upstream (Tablet -> Mac): 4-byte LE length prefix + raw TMTV (touch) or KMTV (key) packet.
/// Eliminates Wi-Fi UDP 32-fragment burst drops and delivers <2 ms USB-C transport latency.
final class TcpStreamServer {
    private let port: UInt16
    private let onTouch: (TouchFrame) -> Void
    private let onKey: (KeyEvent) -> Void
    private let onPointer: (PointerEvent) -> Void
    private let onClientConnected: () -> Void

    private var listenFd: Int32 = -1
    private var clientFd: Int32 = -1
    private let clientLock = NSLock()
    private let sendLock = NSLock()
    private var frameSeq: UInt32 = 0
    private var running = false
    private var acceptThread: Thread?

    init(
        port: UInt16,
        onTouch: @escaping (TouchFrame) -> Void,
        onKey: @escaping (KeyEvent) -> Void,
        onPointer: @escaping (PointerEvent) -> Void,
        onClientConnected: @escaping () -> Void
    ) {
        self.port = port
        self.onTouch = onTouch
        self.onKey = onKey
        self.onPointer = onPointer
        self.onClientConnected = onClientConnected
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "TcpStreamServer", code: Int(errno)) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 4) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: "TcpStreamServer", code: Int(err))
        }

        listenFd = fd
        running = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "TcpStreamServer-Accept"
        t.start()
        acceptThread = t
        print("[TcpStreamServer] Listening on 0.0.0.0:\(port) (USB-C adb reverse ready)")
    }

    func sendFrame(_ data: Data, isKeyframe: Bool, isHevc: Bool, captureTsUs: UInt64) {
        clientLock.lock()
        let fd = clientFd
        clientLock.unlock()
        guard fd >= 0 else { return }

        sendLock.lock()
        defer { sendLock.unlock() }

        frameSeq &+= 1
        let flags: UInt8 = (isKeyframe ? 1 : 0) | (isHevc ? 2 : 0)
        var hdr = Data(capacity: 24)
        appendLE(&hdr, WireProtocol.videoMagic)
        hdr.append(WireProtocol.version)
        hdr.append(flags)
        appendLE(&hdr, UInt16(0))
        appendLE(&hdr, frameSeq)
        appendLE(&hdr, captureTsUs)
        appendLE(&hdr, UInt32(data.count))

        if !writeAll(fd, hdr) || !writeAll(fd, data) {
            dropClient(fd)
        }
    }

    func stop() {
        running = false
        if listenFd >= 0 { Darwin.close(listenFd); listenFd = -1 }
        clientLock.lock()
        if clientFd >= 0 { Darwin.close(clientFd); clientFd = -1 }
        clientLock.unlock()
    }

    private func acceptLoop() {
        while running && listenFd >= 0 {
            var caddr = sockaddr_in()
            var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &caddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFd, $0, &clen)
                }
            }
            if cfd < 0 {
                if errno == EINTR { continue }
                usleep(50_000)
                continue
            }
            var yes: Int32 = 1
            setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var bufSz: Int32 = 4 * 1024 * 1024
            setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &bufSz, socklen_t(MemoryLayout<Int32>.size))

            clientLock.lock()
            let old = clientFd
            clientFd = cfd
            clientLock.unlock()
            if old >= 0 { Darwin.close(old) }

            print("[TcpStreamServer] Tablet connected via TCP (fd=\(cfd))")
            onClientConnected()

            let rx = Thread { [weak self] in self?.readUpstreamLoop(cfd) }
            rx.name = "TcpStreamServer-Rx"
            rx.start()
        }
    }

    private func readUpstreamLoop(_ fd: Int32) {
        var lenBE: UInt32 = 0
        while running {
            let okLen = withUnsafeMutableBytes(of: &lenBE) { readExact(fd, $0.baseAddress!, 4) }
            if !okLen { break }
            let pktLen = Int(UInt32(littleEndian: lenBE))
            if pktLen <= 0 || pktLen > 4096 { break }
            var buf = Data(count: pktLen)
            let okBody = buf.withUnsafeMutableBytes { readExact(fd, $0.baseAddress!, pktLen) }
            if !okBody { break }

            if let tf = TouchFrame.decode(from: buf) {
                onTouch(tf)
            } else if let ke = KeyEvent.decode(from: buf) {
                onKey(ke)
            } else if let pe = PointerEvent.decode(from: buf) {
                onPointer(pe)
            }
        }
        dropClient(fd)
    }

    private func dropClient(_ fd: Int32) {
        clientLock.lock()
        if clientFd == fd {
            clientFd = -1
            Darwin.close(fd)
            print("[TcpStreamServer] Tablet disconnected")
        }
        clientLock.unlock()
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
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

    private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ val: T) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
