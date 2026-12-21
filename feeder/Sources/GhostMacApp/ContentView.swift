import AppKit
import SwiftUI

@MainActor
final class ContentUIState: ObservableObject {
    @Published var showingCreateSheet = false
    @Published var editingVM: GhostVMConfig? = nil
    @Published var showingAppPrefs = false
    @Published var isMouseCaptured = true
    let detachedController = DetachedVMWindowController()
}

struct ContentView: View {
    @EnvironmentObject var store: VMStore
    @StateObject private var ui = ContentUIState()

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailPane
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $ui.showingCreateSheet) {
            CreateVMSheet().environmentObject(store)
        }
        .sheet(item: $ui.editingVM) { vm in
            VMSettingsSheet(vm: vm).environmentObject(store)
        }
        .sheet(isPresented: $ui.showingAppPrefs) {
            AppStartupPrefsSheet().environmentObject(store)
        }
        .sheet(isPresented: $store.showMouseShortcutTip) {
            MouseShortcutTipSheet().environmentObject(store)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let vm = store.selectedVM {
                    let st = store.state(for: vm.id)
                    if st == .running {
                        Button {
                            ui.detachedController.openWindow(for: vm, store: store)
                        } label: {
                            Label("New Display Window", systemImage: "macwindow.badge.plus")
                        }
                        .help("Open VM display in a separate fullscreen-capable window")
                        Button {
                            store.restartVM(vm)
                        } label: {
                            Label("Restart", systemImage: "arrow.clockwise")
                        }
                        Button {
                            store.shutDownVM(vm)
                        } label: {
                            Label("Shut Down", systemImage: "power")
                        }
                        Button {
                            NSApp.keyWindow?.toggleFullScreen(nil)
                        } label: {
                            Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    } else {
                        Button {
                            store.startVM(vm)
                        } label: {
                            Label("Start", systemImage: "play.fill")
                        }
                        .disabled(st == .starting)
                    }
                    Button {
                        ui.editingVM = vm
                    } label: {
                        Label("VM Settings", systemImage: "slider.horizontal.3")
                    }
                }
                Button {
                    ui.showingAppPrefs = true
                } label: {
                    Label("Startup Preferences", systemImage: "gearshape")
                }
            }
        }
    }

    private var sidebar: some View {
        List(selection: Binding(
            get: { store.selectedVMId },
            set: { store.selectVM($0) }
        )) {
            Section("Virtual Machines") {
                ForEach(store.vms) { vm in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(statusColor(for: store.state(for: vm.id)))
                            .frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text("\(vm.model) • \(vm.memoryGB) GB • \(store.state(for: vm.id).rawValue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 4)
                    .tag(vm.id)
                    .contextMenu {
                        let st = store.state(for: vm.id)
                        if st == .stopped {
                            Button("Start VM") { store.startVM(vm) }
                        } else {
                            Button("Restart VM") { store.restartVM(vm) }
                            Button("Shut Down VM") { store.shutDownVM(vm) }
                        }
                        Divider()
                        Button("Settings (Memory & Identity)…") {
                            ui.editingVM = vm
                        }
                        Button("Export VM Logs…") {
                            store.exportLogs(for: vm)
                        }
                        Divider()
                        Button("Delete VM", role: .destructive) {
                            store.deleteVM(vm)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        ui.showingCreateSheet = true
                    } label: {
                        Label("New VM", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        store.importLocalVMFromPanel()
                    } label: {
                        Label("Import…", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .help("Import a local VM image (.dmg, .img, .ipsw) or VM config (.json)")
                    Spacer()
                }
                Text(store.statusLog)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(10)
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let vm = store.selectedVM {
            let st = store.state(for: vm.id)
            if st == .running {
                ZStack(alignment: .top) {
                    MetalViewportRepresentable(
                        host: "127.0.0.1",
                        port: UInt16(vm.panelPort),
                        shmPath: "\(store.workspaceRoot)/tmp/mactouch-gpu-surface-ram.bin",
                        suppressCursorUntilPointer: store.shouldSuppressCursorUntilPointer,
                        onMouseCaptureChanged: { captured in
                            DispatchQueue.main.async {
                                ui.isMouseCaptured = captured
                            }
                        }
                    )
                    .aspectRatio(CGFloat(vm.panelWidth) / CGFloat(max(1, vm.panelHeight)), contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)

                    if !ui.isMouseCaptured {
                        Text("Host Mouse Active — Press ⌃⌥G to return control to Guest VM")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color.black.opacity(0.45))))
                            .padding(.top, 10)
                    }
                }
            } else {
                vmOverviewCard(vm: vm, state: st)
            }
        } else {
            emptyWelcomePane
        }
    }

    private var emptyWelcomePane: some View {
        VStack(spacing: 20) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            Text("Welcome to GhostMac")
                .font(.largeTitle.bold())
            Text("Run custom device-tree ARM64 macOS VMs on Apple Silicon with zero-copy Metal rendering.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)

            HStack(spacing: 14) {
                Button {
                    ui.showingCreateSheet = true
                } label: {
                    Label("Create Virtual Machine", systemImage: "plus.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    store.importLocalVMFromPanel()
                } label: {
                    Label("Import Local VM…", systemImage: "square.and.arrow.down")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                if store.vms.isEmpty {
                    Button("Import Existing Local VM") {
                        store.importExistingDefaultVM()
                    }
                    .controlSize(.large)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private func vmOverviewCard(vm: GhostVMConfig, state: VMRunState) -> some View {
        VStack(spacing: 22) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 56))
                .foregroundStyle(.blue)

            VStack(spacing: 4) {
                Text(vm.name).font(.title.bold())
                Text("\(vm.macOSVersion) (\(vm.macOSBuild)) • \(vm.model) • \(vm.cpuBrand)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 24) {
                specBadge(title: "Memory", value: "\(vm.memoryGB) GB")
                specBadge(title: "Disk", value: "\(vm.diskGB) GB")
                specBadge(title: "CPU", value: "\(vm.vcpus) vCPUs")
                specBadge(title: "Display", value: "\(vm.panelWidth)×\(vm.panelHeight)@\(vm.panelPPI)")
            }

            if let err = store.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }

            HStack(spacing: 12) {
                Button {
                    store.startVM(vm)
                } label: {
                    Label(state == .starting ? "Starting…" : "Start Virtual Machine", systemImage: "play.fill")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(state == .starting)

                Button {
                    ui.editingVM = vm
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private func specBadge(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func statusColor(for st: VMRunState) -> Color {
        switch st {
        case .running: return .green
        case .starting, .restarting, .stopping: return .orange
        case .stopped: return .gray
        }
    }
}

struct AppStartupPrefsSheet: View {
    @EnvironmentObject var store: VMStore
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("GhostMac Preferences").font(.title3.bold())
                Spacer()
                Button("Done") {
                    store.savePreferences()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            Divider()
            Form {
                Section("Startup Behavior") {
                    Picker("When GhostMac Opens", selection: $store.preferences.startupBehavior) {
                        ForEach(StartupBehavior.allCases) { b in
                            Text(b.label).tag(b)
                        }
                    }
                    if store.preferences.startupBehavior == .specificVM {
                        Picker("Default VM", selection: $store.preferences.startupVMId) {
                            ForEach(store.vms) { vm in
                                Text(vm.name).tag(Optional(vm.id))
                            }
                        }
                    }
                }
                Section("Touch MacBook & Cursor Behavior") {
                    Toggle("Hide guest cursor on Touch MacBook until mouse/trackpad is used", isOn: $store.preferences.hideCursorUntilPointerOnTouchMac)
                    Text("Detected Host: \(store.hostModel.isEmpty ? "Unknown" : store.hostModel) • \(store.hostGPUName) • Touch MacBook: \(store.isHostTouchMacBook ? "Yes" : "No")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Hide ⌃⌥G mouse-switch tip on VM launch", isOn: $store.preferences.hideMouseShortcutTip)
                }
                Section("Diagnostics & Logs") {
                    Button {
                        store.exportLogs(for: nil)
                    } label: {
                        Label("Export All VM Logs (.tar.gz)…", systemImage: "square.and.arrow.up")
                    }
                }
                Section("Workspace") {
                    TextField("GhostMac Workspace Directory", text: $store.preferences.workspaceRoot)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 460)
    }
}

final class ShortcutTipState: ObservableObject {
    @Published var dontShowAgain = false
}

struct MouseShortcutTipSheet: View {
    @EnvironmentObject var store: VMStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var tip = ShortcutTipState()

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "cursorarrow.click.2")
                .font(.system(size: 44))
                .foregroundStyle(.blue)
            Text("Host ↔ Guest Mouse Switching")
                .font(.title2.bold())
            Text("Press  ⌃ ⌥ G  (Control + Option + G) at any time to switch mouse control between the guest VM and your host Mac.")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)

            Toggle("Don't show this tip again", isOn: $tip.dontShowAgain)
                .padding(.top, 4)

            Button("Got It") {
                if tip.dontShowAgain {
                    store.preferences.hideMouseShortcutTip = true
                    store.savePreferences()
                }
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(width: 440)
    }
}
