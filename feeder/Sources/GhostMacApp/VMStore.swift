import AppKit
import Foundation
import Metal
import SwiftUI
import UniformTypeIdentifiers

/// Central VM Library, Startup Preferences, Host Hardware Detection, Log Exporter & Lifecycle Controller.
@MainActor
final class VMStore: ObservableObject {
    @Published var vms: [GhostVMConfig] = []
    @Published var selectedVMId: UUID? = nil
    @Published var runStates: [UUID: VMRunState] = [:]
    @Published var preferences: AppPreferences = AppPreferences()
    @Published var lastError: String? = nil
    @Published var statusLog: String = "Ready"
    @Published var showMouseShortcutTip: Bool = false
    @Published var hostModel: String = ""
    @Published var hostGPUName: String = ""
    @Published var isHostTouchMacBook: Bool = false
    @Published var isHostM5Pro: Bool = false
    @Published var isHostM6: Bool = false

    private let appSupportDir: URL
    private let vmsFileURL: URL
    private let prefsFileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appSupportDir = base.appendingPathComponent("GhostMac", isDirectory: true)
        vmsFileURL = appSupportDir.appendingPathComponent("vms.json")
        prefsFileURL = appSupportDir.appendingPathComponent("preferences.json")
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)

        load()
        detectHostHardware()
        detectWorkspaceIfNeeded()
        migrateCatalinaDiskPathsIfNeeded()
        applyStartupSelection()
        refreshRunningState()
    }

    nonisolated static func fullCatalinaRootfsPath(root: String) -> String? {
        let candidate = "\(root)/vm-base/catalina-10.15.7-rootfs"
        let plist = "\(candidate)/System/Library/CoreServices/SystemVersion.plist"
        return FileManager.default.fileExists(atPath: plist) ? candidate : nil
    }

    private func migrateCatalinaDiskPathsIfNeeded() {
        guard let fullRootfs = Self.fullCatalinaRootfsPath(root: workspaceRoot) else { return }
        var changed = false
        for idx in vms.indices {
            let vm = vms[idx]
            let isCatalina = vm.isX86VM && (vm.macOSVersion.contains("10.15") || vm.macOSVersion.localizedCaseInsensitiveContains("catalina"))
            guard isCatalina else { continue }
            let trimmed = vm.diskImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased().hasSuffix("basesystem.dmg") {
                vms[idx].diskImagePath = fullRootfs
                changed = true
            }
        }
        if changed {
            saveVMs()
        }
    }

    private func detectHostHardware() {
        hostModel = Self.sysctlString("hw.model")
        hostGPUName = MTLCreateSystemDefaultDevice()?.name ?? "Apple Silicon"
        let cpuCount = ProcessInfo.processInfo.processorCount
        isHostM5Pro = hostGPUName.localizedCaseInsensitiveContains("M5 Pro") || (hostGPUName.contains("M5") && cpuCount == 15)
        isHostM6 = hostGPUName.localizedCaseInsensitiveContains("M6") || (hostGPUName.contains("M6") && cpuCount == 12)
        // Touch MacBook detection: Mac17,11 / Mac17,12 or built-in AppleMultitouchTouchscreen HID service
        let touchModels: Set<String> = ["Mac17,11", "Mac17,12"]
        let hasTouchHID = Self.runShell("ioreg -r -c AppleMultitouchDevice -l 2>/dev/null | grep -qiE 'Touchscreen|Touch Display'") == 0
        isHostTouchMacBook = touchModels.contains(hostModel) || hasTouchHID
    }

    nonisolated private static func sysctlString(_ key: String) -> String {
        var size: size_t = 0
        sysctlbyname(key, nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(key, &buf, &size, nil, 0)
        return String(cString: buf)
    }

    var shouldSuppressCursorUntilPointer: Bool {
        preferences.hideCursorUntilPointerOnTouchMac && isHostTouchMacBook
    }

    var workspaceRoot: String {
        if !preferences.workspaceRoot.isEmpty, FileManager.default.fileExists(atPath: preferences.workspaceRoot) {
            return preferences.workspaceRoot
        }
        return autoDetectWorkspaceRoot()
    }

    var selectedVM: GhostVMConfig? {
        guard let id = selectedVMId else { return nil }
        return vms.first(where: { $0.id == id })
    }

    func state(for id: UUID) -> VMRunState {
        runStates[id] ?? .stopped
    }

    func selectVM(_ id: UUID?) {
        selectedVMId = id
        if let id {
            preferences.lastOpenedVMId = id
            savePreferences()
        }
    }

    func addVM(_ vm: GhostVMConfig) {
        vms.append(vm)
        saveVMs()
        selectVM(vm.id)
    }

    func updateVM(_ vm: GhostVMConfig) {
        if let idx = vms.firstIndex(where: { $0.id == vm.id }) {
            vms[idx] = vm
            saveVMs()
        }
    }

    func deleteVM(_ vm: GhostVMConfig) {
        if state(for: vm.id) != .stopped {
            shutDownVM(vm)
        }
        vms.removeAll { $0.id == vm.id }
        runStates.removeValue(forKey: vm.id)
        if selectedVMId == vm.id {
            selectedVMId = vms.first?.id
        }
        if preferences.startupVMId == vm.id {
            preferences.startupVMId = nil
        }
        if preferences.lastOpenedVMId == vm.id {
            preferences.lastOpenedVMId = selectedVMId
        }
        saveVMs()
        savePreferences()
    }

    func importExistingDefaultVM() {
        let root = workspaceRoot
        let disk = (root as NSString).appendingPathComponent("ikernel-bridge/linux-vm/mac-pro-root.img")
        let vm = GhostVMConfig.defaultTouchMac(diskPath: FileManager.default.fileExists(atPath: disk) ? disk : "")
        addVM(vm)
    }

    func importLocalVMFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Local Virtual Machine"
        panel.message = "Select a local disk image (.dmg, .img, .ipsw, .raw), VM config (.json), or rootfs directory"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let downloadsDir = URL(fileURLWithPath: "\(workspaceRoot)/downloads")
        if FileManager.default.fileExists(atPath: downloadsDir.path) {
            panel.directoryURL = downloadsDir
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importLocalVM(from: url)
    }

    func importLocalVM(from url: URL) {
        let path = url.path
        let ext = url.pathExtension.lowercased()
        let lowerName = url.lastPathComponent.lowercased()

        // 1. JSON VM config import
        if ext == "json", let data = try? Data(contentsOf: url) {
            if let list = try? JSONDecoder().decode([GhostVMConfig].self, from: data), !list.isEmpty {
                for var item in list {
                    item.id = UUID()
                    addVM(item)
                }
                statusLog = "Imported \(list.count) VM(s) from \(url.lastPathComponent)"
                return
            } else if var single = try? JSONDecoder().decode(GhostVMConfig.self, from: data) {
                single.id = UUID()
                addVM(single)
                statusLog = "Imported \(single.name)"
                return
            }
        }

        // 2. Auto-detect disk size (fallback 32 GB)
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let detectedGB = max(16, min(512, Int(max(1, bytes / (1024 * 1024 * 1024)))))
        let baseName = url.deletingPathExtension().lastPathComponent

        // 3. Auto-detect Catalina / Mojave x86_64 vs ARM64 macOS
        let isCatalina = lowerName.contains("catalina") || lowerName.contains("10.15") || (ext == "dmg" && lowerName.contains("basesystem"))
        let isMojave = lowerName.contains("mojave") || lowerName.contains("10.14")

        if isCatalina || isMojave {
            let preset = IdentityPreset.all.first(where: { $0.id == "mbp16-catalina-i9" }) ?? IdentityPreset.all[0]
            let resolvedPath: String = {
                if isCatalina,
                   path.lowercased().hasSuffix("basesystem.dmg"),
                   let fullRootfs = Self.fullCatalinaRootfsPath(root: workspaceRoot) {
                    return fullRootfs
                }
                return path
            }()
            let vm = GhostVMConfig(
                name: isCatalina ? "macOS 10.15.7 Catalina (Rosetta 2)" : "macOS 10.14.6 Mojave (Rosetta 2)",
                macOSVersion: isCatalina
                    ? "macOS 10.15.7 (Catalina — x86_64 Rosetta 2 + Metal)"
                    : "macOS 10.14.6 (Mojave — x86_64 Experimental)",
                macOSBuild: isCatalina ? "19H2026" : "18G9323",
                model: preset.model,
                cpuBrand: preset.cpuBrand,
                board: preset.board,
                targetType: preset.targetType,
                hostname: preset.hostname,
                serial: "C02GHOSTX86",
                memoryGB: 4,
                diskGB: max(32, detectedGB),
                vcpus: 4,
                panelWidth: 1280,
                panelHeight: 800,
                panelPPI: 144,
                dynamicIsland: .off,
                gpuOptimization: .auto,
                diskImagePath: resolvedPath,
                panelPort: 27042
            )
            addVM(vm)
            statusLog = "Imported \(vm.name)"
        } else {
            var vm = GhostVMConfig.defaultTouchMac(diskPath: path)
            vm.name = baseName.isEmpty ? "Imported macOS VM" : baseName
            vm.diskGB = max(32, detectedGB)
            addVM(vm)
            statusLog = "Imported \(vm.name)"
        }
    }

    // MARK: - Lifecycle Actions (Start / Restart / Shut Down)

    func startVM(_ vm: GhostVMConfig) {
        lastError = nil
        runStates[vm.id] = .starting
        statusLog = "Starting \(vm.name) (\(vm.model), \(vm.memoryGB) GB RAM)…"
        if !preferences.hideMouseShortcutTip {
            showMouseShortcutTip = true
        }

        let root = workspaceRoot
        let hostIsM5Pro = isHostM5Pro
        let hostIsM6 = isHostM6
        Task.detached { [weak self] in
            let (ok, errText) = Self.launchStack(root: root, vm: vm, hostIsM5Pro: hostIsM5Pro, hostIsM6: hostIsM6)
            await MainActor.run {
                guard let self else { return }
                if ok {
                    self.runStates[vm.id] = .running
                    self.statusLog = "\(vm.name) is running"
                } else {
                    self.runStates[vm.id] = .stopped
                    self.lastError = errText ?? "Failed to start \(vm.name). Check logs/ghostmac-app-launch.log"
                    self.statusLog = "Start failed"
                }
            }
        }
    }

    // MARK: - Log Export (Single VM or All VMs)

    func exportLogs(for vm: GhostVMConfig?) {
        let panel = NSSavePanel()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = fmt.string(from: Date())
        let slug = vm?.name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "\"", with: "") ?? "all-vms"
        panel.nameFieldStringValue = "ghostmac-logs-\(slug)-\(stamp).tar.gz"
        panel.allowedContentTypes = [.gzip]
        guard panel.runModal() == .OK, let dstURL = panel.url else { return }

        let root = workspaceRoot
        let vmsSnapshot = vm != nil ? [vm!] : vms
        statusLog = "Exporting logs…"

        Task.detached { [weak self] in
            let staging = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ghostmac-log-export-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }

            // 1. Export sanitized VM config metadata (no keys/secrets)
            if let data = try? JSONEncoder().encode(vmsSnapshot) {
                try? data.write(to: staging.appendingPathComponent("vm-configs.json"))
            }

            // 2. Copy host runtime logs
            let logsDir = URL(fileURLWithPath: "\(root)/logs")
            if let files = try? FileManager.default.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension == "log" {
                    try? FileManager.default.copyItem(at: f, to: staging.appendingPathComponent(f.lastPathComponent))
                }
            }

            // 3. Pull guest ikernel-launchd.log if Debian VM is reachable
            let key = "\(root)/tmp/debian_id_ed25519"
            if FileManager.default.fileExists(atPath: key) {
                _ = Self.runShell("ssh -i \"\(key)\" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 root@127.0.0.1 'cat /tmp/ikernel-launchd.log' > \"\(staging.path)/guest-ikernel-launchd.log\" 2>/dev/null || true")
            }

            let rc = Self.runShell("tar -czf \"\(dstURL.path)\" -C \"\(staging.path)\" .")
            await MainActor.run {
                guard let self else { return }
                self.statusLog = (rc == 0) ? "Exported logs to \(dstURL.lastPathComponent)" : "Log export failed"
            }
        }
    }

    func restartVM(_ vm: GhostVMConfig) {
        lastError = nil
        runStates[vm.id] = .restarting
        statusLog = "Restarting \(vm.name)…"
        let root = workspaceRoot
        Task.detached { [weak self] in
            let key = "\(root)/tmp/debian_id_ed25519"
            let cmd = """
            ssh -i "\(key)" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=3 root@127.0.0.1 '
              echo "restart" > /srv/mac-pro/ikernel.reboot
              for p in /proc/[0-9]*; do
                [ "$(readlink "$p/exe" 2>/dev/null)" = "/mnt/host/dist/bin/ikernel-linux-arm64" ] && kill -9 "${p#/proc/}" 2>/dev/null || true
              done
            ' >/dev/null 2>&1
            """
            let rc = Self.runShell(cmd)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                guard let self else { return }
                if rc == 0 {
                    self.runStates[vm.id] = .running
                    self.statusLog = "\(vm.name) restarted"
                } else {
                    // Fallback: full restart
                    self.startVM(vm)
                }
            }
        }
    }

    func shutDownVM(_ vm: GhostVMConfig) {
        lastError = nil
        runStates[vm.id] = .stopping
        statusLog = "Shutting down \(vm.name)…"
        let root = workspaceRoot
        Task.detached { [weak self] in
            let stopScript = "\(root)/scripts/stop-ikernel-stack.sh"
            if FileManager.default.isExecutableFile(atPath: stopScript) {
                _ = Self.runShell("\"\(stopScript)\" >/dev/null 2>&1")
            } else {
                _ = Self.runShell("pkill -f mac-touch-feeder; pkill -f ikernel-debian-arm64; pkill -f ikernel-bridge/dist/bin/gpu-host")
            }
            _ = Self.runShell("pkill -f rosetta-vz-runner 2>/dev/null || true; pkill -f '19501' 2>/dev/null || true; hdiutil detach /tmp/catalina_full_mnt -force >/dev/null 2>&1 || true")
            await MainActor.run {
                guard let self else { return }
                self.runStates[vm.id] = .stopped
                self.statusLog = "\(vm.name) stopped"
            }
        }
    }

    func refreshRunningState() {
        let alive = Self.runShell("pgrep -f ikernel-debian-arm64 >/dev/null 2>&1") == 0
        if alive, let first = selectedVM ?? vms.first {
            runStates[first.id] = .running
        }
    }

    // MARK: - Persistence

    private func load() {
        if let data = try? Data(contentsOf: vmsFileURL),
           let decoded = try? JSONDecoder().decode([GhostVMConfig].self, from: data) {
            vms = decoded
        }
        if let data = try? Data(contentsOf: prefsFileURL),
           let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data) {
            preferences = decoded
        }
    }

    func saveVMs() {
        if let data = try? JSONEncoder().encode(vms) {
            try? data.write(to: vmsFileURL)
        }
    }

    func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) {
            try? data.write(to: prefsFileURL)
        }
    }

    private func applyStartupSelection() {
        switch preferences.startupBehavior {
        case .lastOpened:
            if let last = preferences.lastOpenedVMId, vms.contains(where: { $0.id == last }) {
                selectedVMId = last
            } else {
                selectedVMId = vms.first?.id
            }
        case .specificVM:
            if let spec = preferences.startupVMId, vms.contains(where: { $0.id == spec }) {
                selectedVMId = spec
            } else {
                selectedVMId = vms.first?.id
            }
        case .dashboard:
            selectedVMId = nil
        }
    }

    private func detectWorkspaceIfNeeded() {
        if preferences.workspaceRoot.isEmpty {
            preferences.workspaceRoot = autoDetectWorkspaceRoot()
            savePreferences()
        }
    }

    private func autoDetectWorkspaceRoot() -> String {
        let candidates = [
            // Relative to GhostMac.app inside dist/
            URL(fileURLWithPath: Bundle.main.bundlePath).deletingLastPathComponent().deletingLastPathComponent().path,
            // Relative to feeder/.build/release/GhostMac
            URL(fileURLWithPath: Bundle.main.executablePath ?? "").deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path,
            "/Volumes/jxd0928sb2/mac mini android/mac-touch-vm",
            FileManager.default.currentDirectoryPath
        ]
        for c in candidates {
            if FileManager.default.fileExists(atPath: (c as NSString).appendingPathComponent("ikernel-bridge")) {
                return c
            }
        }
        return candidates[2]
    }

    // MARK: - Shell Helpers

    nonisolated private static func runShell(_ command: String) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-lc", command]
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    nonisolated private static func launchStack(root: String, vm: GhostVMConfig, hostIsM5Pro: Bool, hostIsM6: Bool) -> (Bool, String?) {
        let tmpDir = "\(root)/tmp"
        let logFile = "\(root)/logs/ghostmac-app-launch.log"
        try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: "\(root)/logs", withIntermediateDirectories: true)

        let profilePath = "\(tmpDir)/ghostmac-active-profile.toml"
        let profileToml = """
        name = "\(vm.name.replacingOccurrences(of: "\"", with: ""))"
        description = "Generated by GhostMac.app"

        [identity]
        model = "\(vm.model)"
        cpu_brand = "\(vm.cpuBrand)"
        board = "\(vm.board)"
        target_type = "\(vm.targetType)"
        hostname = "\(vm.hostname)"
        serial = "\(vm.serial)"

        [display]
        width = \(vm.panelWidth)
        height = \(vm.panelHeight)
        ppi = \(vm.panelPPI)
        refresh_hz = 60
        touch_rotate = 0
        dynamic_island = "\(vm.dynamicIsland.rawValue)"
        window_title = "GhostMac — \(vm.name.replacingOccurrences(of: "\"", with: ""))"
        """
        do {
            try profileToml.write(toFile: profilePath, atomically: true, encoding: .utf8)
        } catch {
            return (false, "Failed to write profile: \(error.localizedDescription)")
        }

        let useM6Opt = (vm.gpuOptimization == .m6_12c12g) || (vm.gpuOptimization == .auto && hostIsM6)
        let useM5ProOpt = (vm.gpuOptimization == .m5Pro15c16g) || (vm.gpuOptimization == .auto && hostIsM5Pro)
        let gpuOptEnv: String
        if useM6Opt {
            gpuOptEnv = "export GHOSTMAC_GPU_OPT_PROFILE=m6-12c12g REIMS_VGPU_CMD_THREADS=3 REIMS_VGPU_GPU_CORES=12 REIMS_VGPU_PREFER_SHARED_HEAP=1 REIMS_VGPU_LOW_LATENCY_SUBMIT=1"
        } else if useM5ProOpt {
            gpuOptEnv = "export GHOSTMAC_GPU_OPT_PROFILE=m5-pro-15c16g REIMS_VGPU_CMD_THREADS=4 REIMS_VGPU_GPU_CORES=16 REIMS_VGPU_PREFER_SHARED_HEAP=1"
        } else {
            gpuOptEnv = "export GHOSTMAC_GPU_OPT_PROFILE=standard"
        }

        let isX86Legacy = vm.isX86VM
        let effectiveDiskPath: String = {
            if isX86Legacy {
                let trimmed = vm.diskImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
                if (trimmed.isEmpty || trimmed.lowercased().hasSuffix("basesystem.dmg")),
                   let fullRootfs = Self.fullCatalinaRootfsPath(root: root) {
                    return fullRootfs
                }
            }
            return vm.diskImagePath
        }()
        let translatorArgs: String
        if isX86Legacy {
            let bin = vm.effectiveCustomTranslatorPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if vm.effectiveX86Translator != .rosetta && !bin.isEmpty {
                translatorArgs = " --translator \"\(vm.effectiveX86Translator.rawValue)\" --translator-bin \"\(bin)\""
            } else {
                translatorArgs = " --translator \"\(vm.effectiveX86Translator.rawValue)\""
            }
        } else {
            translatorArgs = ""
        }
        let launcherScript = isX86Legacy
            ? "\"\(root)/scripts/start-catalina-rosetta.sh\" --profile \"\(profilePath)\" --ram-gb \(vm.memoryGB) --disk \"\(effectiveDiskPath)\"\(translatorArgs)"
            : "\"\(root)/scripts/start-ikernel-stack.sh\" --no-tablet --profile \"\(profilePath)\""
        let cmd = """
        export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        \(gpuOptEnv)
        \(launcherScript) > "\(logFile)" 2>&1
        """
        let rc = runShell(cmd)
        if rc == 0 {
            return (true, nil)
        }
        let tail = (try? String(contentsOfFile: logFile, encoding: .utf8))?
            .split(separator: "\n").suffix(3).joined(separator: " | ")
        return (false, "Start failed (exit \(rc)): \(tail ?? "see logs/ghostmac-app-launch.log")")
    }
}
