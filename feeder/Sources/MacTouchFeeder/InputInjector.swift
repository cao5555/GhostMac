import Foundation

/// Transforms normalized tablet touch coordinates using the configured rotation/affine matrix
/// and forwards MT frames to the QEMU virtual multitouch device (M3 milestone).
final class InputInjector {
    private let config: FeederConfig

    init(config: FeederConfig) {
        self.config = config
    }

    func map(_ x: Float, _ y: Float) -> (Float, Float) {
        var rx = x
        var ry = y
        switch config.rotationDeg % 360 {
        case 90: (rx, ry) = (1.0 - y, x)
        case 180: (rx, ry) = (1.0 - x, 1.0 - y)
        case 270: (rx, ry) = (y, 1.0 - x)
        default: break
        }
        if config.flipX { rx = 1.0 - rx }
        if config.flipY { ry = 1.0 - ry }
        let mx = min(1.0, max(0.0, rx * config.scaleX + config.offsetX))
        let my = min(1.0, max(0.0, ry * config.scaleY + config.offsetY))
        return (mx, my)
    }

    func inject(_ frame: TouchFrame) {
        // M3 milestone: write binary MT frame to config.touchInjectSocket (QEMU MT Unix socket).
        _ = frame.pointers.map { map($0.normX, $0.normY) }
    }
}
