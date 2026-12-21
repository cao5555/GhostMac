import AppKit
import SwiftUI

final class DetachedWindowState: ObservableObject {
    @Published var isFullScreen = false
    @Published var isMouseCaptured = true
    @Published var islandHovered = false
    @Published var islandOffset: CGSize = .zero
    var dragStartOffset: CGSize = .zero
}

/// Standalone pop-out VM display window with fullscreen support and a translucent
/// top-center Dynamic Island control pill (Restart / Shut Down / Exit Fullscreen).
@MainActor
final class DetachedVMWindowController: NSObject, NSWindowDelegate {
    private var windows: [UUID: NSWindow] = [:]
    private var states: [UUID: DetachedWindowState] = [:]

    func openWindow(for vm: GhostVMConfig, store: VMStore) {
        if let existing = windows[vm.id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let winState = DetachedWindowState()
        states[vm.id] = winState

        let w: CGFloat = 1280
        let h = (w * CGFloat(vm.panelHeight) / CGFloat(max(1, vm.panelWidth))).rounded()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "GhostMac — \(vm.name) (\(vm.model))"
        window.contentAspectRatio = NSSize(width: vm.panelWidth, height: vm.panelHeight)
        window.collectionBehavior = [.fullScreenPrimary]
        window.center()
        window.delegate = self

        let rootView = DetachedVMDisplayView(
            vm: vm,
            store: store,
            winState: winState,
            onToggleFullScreen: { [weak window] in
                window?.toggleFullScreen(nil)
            },
            onShutDownAndClose: { [weak self, weak window] in
                store.shutDownVM(vm)
                if let w = window {
                    if w.styleMask.contains(.fullScreen) {
                        w.toggleFullScreen(nil)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        w.close()
                        self?.windows.removeValue(forKey: vm.id)
                        self?.states.removeValue(forKey: vm.id)
                    }
                }
            }
        )
        window.contentView = NSHostingView(rootView: rootView)
        window.makeKeyAndOrderFront(nil)
        windows[vm.id] = window
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let pair = windows.first(where: { $0.value === win }) else { return }
        states[pair.key]?.isFullScreen = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let pair = windows.first(where: { $0.value === win }) else { return }
        states[pair.key]?.isFullScreen = false
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow,
              let pair = windows.first(where: { $0.value === win }) else { return }
        windows.removeValue(forKey: pair.key)
        states.removeValue(forKey: pair.key)
    }
}

struct DetachedVMDisplayView: View {
    let vm: GhostVMConfig
    @ObservedObject var store: VMStore
    @ObservedObject var winState: DetachedWindowState
    let onToggleFullScreen: () -> Void
    let onShutDownAndClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            MetalViewportRepresentable(
                host: "127.0.0.1",
                port: UInt16(vm.panelPort),
                shmPath: "\(store.workspaceRoot)/tmp/mactouch-gpu-surface-ram.bin",
                suppressCursorUntilPointer: store.shouldSuppressCursorUntilPointer,
                onMouseCaptureChanged: { captured in
                    DispatchQueue.main.async {
                        winState.isMouseCaptured = captured
                    }
                }
            )
            .aspectRatio(CGFloat(vm.panelWidth) / CGFloat(max(1, vm.panelHeight)), contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)

            // Fullscreen translucent draggable Dynamic Island control pill (Restart / Shut Down / Exit Fullscreen)
            if winState.isFullScreen {
                HStack(spacing: 12) {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                        .help("Drag to move • Double-click to reset position")

                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text(vm.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)

                    Divider()
                        .frame(height: 14)
                        .background(Color.white.opacity(0.3))

                    Button {
                        store.restartVM(vm)
                    } label: {
                        Label("Restart", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)

                    Button {
                        onShutDownAndClose()
                    } label: {
                        Label("Shut Down", systemImage: "power")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red.opacity(0.95))

                    Divider()
                        .frame(height: 14)
                        .background(Color.white.opacity(0.3))

                    Text(winState.isMouseCaptured ? "⌃⌥G Host Mouse" : "Host Mouse Active (⌃⌥G)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.8))

                    Button {
                        onToggleFullScreen()
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .help("Exit Full Screen")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(
                            Capsule()
                                .fill(Color.black.opacity(winState.islandHovered ? 0.55 : 0.35))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(winState.islandHovered ? 0.45 : 0.25), lineWidth: 1)
                        )
                )
                .opacity(winState.islandHovered ? 1.0 : 0.45)
                .padding(.top, 10)
                .offset(winState.islandOffset)
                .gesture(
                    DragGesture()
                        .onChanged { val in
                            winState.islandOffset = CGSize(
                                width: winState.dragStartOffset.width + val.translation.width,
                                height: winState.dragStartOffset.height + val.translation.height
                            )
                        }
                        .onEnded { _ in
                            winState.dragStartOffset = winState.islandOffset
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                        winState.islandOffset = .zero
                        winState.dragStartOffset = .zero
                    }
                }
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.18)) {
                        winState.islandHovered = hovering
                    }
                }
            }
        }
    }
}
