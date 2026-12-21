import Foundation

struct FeederConfig {
    var width: Int = 2560
    var height: Int = 1708
    var fps: Int = 60
    var codec: String = "hevc"
    var bitrateKbps: Int = 25000
    var keyframeIntervalSec: Double = 1.5
    var tabletHost: String = "127.0.0.1"
    var videoPort: UInt16 = 19000
    var touchPort: UInt16 = 19001
    var controlPort: UInt16 = 19002
    var mtuPayloadBytes: Int = 1200
    var shmFramePath: String = "./tmp/vmapple-fb.shm"
    var touchInjectSocket: String = "./tmp/vmapple-mt.sock"
    var rotationDeg: Int = 0
    var flipX: Bool = false
    var flipY: Bool = false
    var scaleX: Float = 1.0
    var scaleY: Float = 1.0
    var offsetX: Float = 0.0
    var offsetY: Float = 0.0

    /// Minimal flat-key TOML parser for config/local.toml (avoids external package dependencies in M0).
    static func load(path: String) throws -> FeederConfig {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        var cfg = FeederConfig()
        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.split(separator: "#", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !line.isEmpty, !line.hasPrefix("["), let eq = line.firstIndex(of: "=") else {
                continue
            }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            switch key {
            case "width": cfg.width = Int(val) ?? cfg.width
            case "height": cfg.height = Int(val) ?? cfg.height
            case "fps": cfg.fps = Int(val) ?? cfg.fps
            case "codec": cfg.codec = val
            case "bitrate_kbps": cfg.bitrateKbps = Int(val) ?? cfg.bitrateKbps
            case "keyframe_interval_sec": cfg.keyframeIntervalSec = Double(val) ?? cfg.keyframeIntervalSec
            case "tablet_host": cfg.tabletHost = val
            case "video_port": cfg.videoPort = UInt16(val) ?? cfg.videoPort
            case "touch_port": cfg.touchPort = UInt16(val) ?? cfg.touchPort
            case "control_port": cfg.controlPort = UInt16(val) ?? cfg.controlPort
            case "mtu_payload_bytes": cfg.mtuPayloadBytes = Int(val) ?? cfg.mtuPayloadBytes
            case "shm_frame_path": cfg.shmFramePath = val
            case "touch_inject_socket": cfg.touchInjectSocket = val
            case "rotation_deg": cfg.rotationDeg = Int(val) ?? cfg.rotationDeg
            case "flip_x": cfg.flipX = (val == "true")
            case "flip_y": cfg.flipY = (val == "true")
            case "scale_x": cfg.scaleX = Float(val) ?? cfg.scaleX
            case "scale_y": cfg.scaleY = Float(val) ?? cfg.scaleY
            case "offset_x": cfg.offsetX = Float(val) ?? cfg.offsetX
            case "offset_y": cfg.offsetY = Float(val) ?? cfg.offsetY
            default: break
            }
        }
        return cfg
    }
}
