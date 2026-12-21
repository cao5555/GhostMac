import Foundation
import Darwin

/// Fragments encoded video frames into MTU-sized UDP datagrams with frameSeq & captureTsUs.
/// Uses a raw POSIX UDP socket with a 4 MB send buffer and light burst pacing to avoid
/// NWConnection's 32-datagram queue cap and Wi-Fi burst drops on 2K IDR keyframes.
final class UdpSender {
    private let fd: Int32
    private var dstAddr: sockaddr_in
    private let mtuPayload: Int
    private var frameSeq: UInt32 = 0

    init(host: String, port: UInt16, mtuPayload: Int) {
        self.mtuPayload = max(512, mtuPayload)
        self.fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        var sndBuf: Int32 = 4 * 1024 * 1024
        setsockopt(self.fd, SOL_SOCKET, SO_SNDBUF, &sndBuf, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        self.dstAddr = addr
    }

    func sendFrame(_ data: Data, isKeyframe: Bool, isHevc: Bool, captureTsUs: UInt64) {
        guard fd >= 0 else { return }
        frameSeq &+= 1
        let totalFrags = max(1, (data.count + mtuPayload - 1) / mtuPayload)
        let flags: UInt8 = (isKeyframe ? 1 : 0) | (isHevc ? 2 : 0)

        var pkt = Data(capacity: WireProtocol.videoHeaderBytes + mtuPayload)
        for idx in 0..<totalFrags {
            let start = idx * mtuPayload
            let end = min(data.count, start + mtuPayload)
            pkt.removeAll(keepingCapacity: true)
            var magic = WireProtocol.videoMagic.littleEndian
            var ver = WireProtocol.version
            var flg = flags
            var fIdx = UInt16(idx).littleEndian
            var fCnt = UInt16(totalFrags).littleEndian
            var rsv: UInt16 = 0
            var seq = frameSeq.littleEndian
            var ts = captureTsUs.littleEndian
            withUnsafeBytes(of: &magic) { pkt.append(contentsOf: $0) }
            pkt.append(&ver, count: 1)
            pkt.append(&flg, count: 1)
            withUnsafeBytes(of: &fIdx) { pkt.append(contentsOf: $0) }
            withUnsafeBytes(of: &fCnt) { pkt.append(contentsOf: $0) }
            withUnsafeBytes(of: &rsv) { pkt.append(contentsOf: $0) }
            withUnsafeBytes(of: &seq) { pkt.append(contentsOf: $0) }
            withUnsafeBytes(of: &ts) { pkt.append(contentsOf: $0) }
            pkt.append(data[start..<end])

            pkt.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &dstAddr) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = Darwin.sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            // Light pacing every 16 datagrams (~19 KB) to prevent Wi-Fi AP tail drops on large IDR bursts
            if (idx & 15) == 15 {
                usleep(120)
            }
        }
    }

    func stop() {
        if fd >= 0 {
            Darwin.close(fd)
        }
    }
}
