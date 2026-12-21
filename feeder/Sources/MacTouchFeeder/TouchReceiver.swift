import Foundation
import Network

/// Listens for little-endian binary multitouch UDP datagrams from the Android tablet.
final class TouchReceiver {
    private var listener: NWListener?
    private let port: UInt16
    private let onFrame: (TouchFrame) -> Void
    private let onKey: ((KeyEvent) -> Void)?
    private let onPointer: ((PointerEvent) -> Void)?

    init(
        port: UInt16,
        onFrame: @escaping (TouchFrame) -> Void,
        onKey: ((KeyEvent) -> Void)? = nil,
        onPointer: ((PointerEvent) -> Void)? = nil
    ) {
        self.port = port
        self.onFrame = onFrame
        self.onKey = onKey
        self.onPointer = onPointer
    }

    func start() throws {
        let listener = try NWListener(using: .udp, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] conn in
            conn.start(queue: DispatchQueue(label: "mac-touch-vm.touch-rx"))
            self?.receiveLoop(on: conn)
        }
        listener.start(queue: DispatchQueue(label: "mac-touch-vm.touch-listener"))
        self.listener = listener
    }

    private func receiveLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] content, _, _, error in
            if let data = content {
                if let frame = TouchFrame.decode(from: data) {
                    self?.onFrame(frame)
                } else if let key = KeyEvent.decode(from: data) {
                    self?.onKey?(key)
                } else if let ptr = PointerEvent.decode(from: data) {
                    self?.onPointer?(ptr)
                }
            }
            if error == nil {
                self?.receiveLoop(on: conn)
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
