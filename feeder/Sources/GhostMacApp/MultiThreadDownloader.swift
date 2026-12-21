import Foundation

/// Multi-threaded HTTP Range downloader with automatic IP geolocation CDN selection.
/// - Detects user IP country via lightweight GeoIP probe (CN -> Mainland China Apple CDN, otherwise Global CDN).
/// - Splits large IPSW/disk image downloads into `threadCount` concurrent HTTP Range chunks.
@MainActor
final class MultiThreadDownloader: ObservableObject {
    @Published var isDetectingRegion = false
    @Published var detectedCountryCode: String = "AUTO"
    @Published var selectedCDNLabel: String = "Auto (Detecting…)"
    @Published var isDownloading = false
    @Published var progress: Double = 0.0
    @Published var downloadedBytes: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var speedMBps: Double = 0.0
    @Published var statusText: String = ""
    @Published var errorMessage: String? = nil

    private var activeTask: Task<Void, Never>?

    func detectRegion() async {
        isDetectingRegion = true
        defer { isDetectingRegion = false }

        // Lightweight GeoIP check with 3-second timeout
        let probes = [
            "https://ipinfo.io/country",
            "https://ifconfig.co/country-iso"
        ]
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        let session = URLSession(configuration: cfg)

        for urlStr in probes {
            guard let url = URL(string: urlStr) else { continue }
            do {
                let (data, resp) = try await session.data(from: url)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200,
                   let code = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   code.count == 2 {
                    detectedCountryCode = code.uppercased()
                    selectedCDNLabel = (detectedCountryCode == "CN")
                        ? "Mainland China CDN (CN)"
                        : "Global Apple CDN (\(detectedCountryCode))"
                    return
                }
            } catch {
                continue
            }
        }
        detectedCountryCode = "GLOBAL"
        selectedCDNLabel = "Global Apple CDN (Fallback)"
    }

    func preferredURL(for release: MacOSReleaseOption, customURL: String) -> String {
        let trimmed = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return (detectedCountryCode == "CN") ? release.cnMirrorURL : release.globalURL
    }

    func startDownload(
        urlString: String,
        destination: URL,
        threadCount: Int = 8,
        onComplete: @escaping (URL) -> Void
    ) {
        cancel()
        errorMessage = nil
        progress = 0
        downloadedBytes = 0
        totalBytes = 0
        speedMBps = 0
        isDownloading = true
        statusText = "Probing server & range support…"

        activeTask = Task {
            do {
                guard let url = URL(string: urlString) else {
                    throw NSError(domain: "GhostMacDownloader", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid download URL."])
                }

                // 1. HEAD request to get Content-Length & Accept-Ranges
                var headReq = URLRequest(url: url)
                headReq.httpMethod = "HEAD"
                let (_, headResp) = try await URLSession.shared.data(for: headReq)
                guard let http = headResp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    let code = (headResp as? HTTPURLResponse)?.statusCode ?? -1
                    throw NSError(domain: "GhostMacDownloader", code: code, userInfo: [NSLocalizedDescriptionKey: "Server returned HTTP \(code). Check URL or CDN availability."])
                }

                let contentLength = http.expectedContentLength
                let supportsRanges = (http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true)
                    && contentLength > Int64(threadCount * 1024 * 1024)

                self.totalBytes = max(0, contentLength)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

                if supportsRanges {
                    self.statusText = "Downloading via \(threadCount) threads (\(selectedCDNLabel))…"
                    try await downloadMultiThreaded(url: url, destination: destination, totalSize: contentLength, threads: threadCount)
                } else {
                    self.statusText = "Downloading single stream (\(selectedCDNLabel))…"
                    try await downloadSingleStream(url: url, destination: destination)
                }

                self.progress = 1.0
                self.isDownloading = false
                self.statusText = "Download complete"
                onComplete(destination)
            } catch is CancellationError {
                self.isDownloading = false
                self.statusText = "Cancelled"
            } catch {
                self.isDownloading = false
                self.errorMessage = error.localizedDescription
                self.statusText = "Failed"
            }
        }
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isDownloading = false
    }

    private func downloadMultiThreaded(url: URL, destination: URL, totalSize: Int64, threads: Int) async throws {
        // Pre-allocate destination file
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let fh = try FileHandle(forWritingTo: destination)
        try fh.truncate(atOffset: UInt64(totalSize))
        try fh.close()

        let chunkSize = totalSize / Int64(threads)
        let startTime = Date()
        let byteCounter = LockedCounter()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<threads {
                let start = Int64(i) * chunkSize
                let end = (i == threads - 1) ? (totalSize - 1) : (start + chunkSize - 1)
                group.addTask {
                    var req = URLRequest(url: url)
                    req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                    let (bytesStream, resp) = try await URLSession.shared.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse, (200...206).contains(http.statusCode) else {
                        throw NSError(domain: "GhostMacDownloader", code: 2, userInfo: [NSLocalizedDescriptionKey: "Chunk \(i) failed"])
                    }
                    let chunkHandle = try FileHandle(forWritingTo: destination)
                    defer { try? chunkHandle.close() }
                    try chunkHandle.seek(toOffset: UInt64(start))

                    var buffer = Data()
                    buffer.reserveCapacity(256 * 1024)
                    for try await byte in bytesStream {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        if buffer.count >= 256 * 1024 {
                            try chunkHandle.write(contentsOf: buffer)
                            let added = Int64(buffer.count)
                            buffer.removeAll(keepingCapacity: true)
                            let cur = byteCounter.add(added)
                            await MainActor.run {
                                self.downloadedBytes = cur
                                self.progress = totalSize > 0 ? min(1.0, Double(cur) / Double(totalSize)) : 0
                                let dt = max(0.2, Date().timeIntervalSince(startTime))
                                self.speedMBps = Double(cur) / (1024.0 * 1024.0) / dt
                            }
                        }
                    }
                    if !buffer.isEmpty {
                        try chunkHandle.write(contentsOf: buffer)
                        let cur = byteCounter.add(Int64(buffer.count))
                        await MainActor.run {
                            self.downloadedBytes = cur
                            self.progress = totalSize > 0 ? min(1.0, Double(cur) / Double(totalSize)) : 0
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    private func downloadSingleStream(url: URL, destination: URL) async throws {
        let startTime = Date()
        let (bytesStream, resp) = try await URLSession.shared.bytes(for: URLRequest(url: url))
        let expected = resp.expectedContentLength
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let fh = try FileHandle(forWritingTo: destination)
        defer { try? fh.close() }

        var buffer = Data()
        buffer.reserveCapacity(256 * 1024)
        var total: Int64 = 0
        for try await byte in bytesStream {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 256 * 1024 {
                try fh.write(contentsOf: buffer)
                total += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                self.downloadedBytes = total
                if expected > 0 { self.progress = min(1.0, Double(total) / Double(expected)) }
                let dt = max(0.2, Date().timeIntervalSince(startTime))
                self.speedMBps = Double(total) / (1024.0 * 1024.0) / dt
            }
        }
        if !buffer.isEmpty {
            try fh.write(contentsOf: buffer)
            total += Int64(buffer.count)
            self.downloadedBytes = total
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0
    func add(_ delta: Int64) -> Int64 {
        lock.lock()
        value += delta
        let v = value
        lock.unlock()
        return v
    }
}
