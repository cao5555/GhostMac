import Foundation
import SwiftUI

/// Central VM Library, Startup Preferences & Lifecycle Controller for GhostMac.app.
@MainActor
final class VMStore: ObservableObject {
    @Published var vms: [GhostVMConfig] = []
    @Published var selectedVMId: UUID? = nil
    @Published var runStates: [UUID: VMRunState] = [:]
    @Published var preferences: AppPreferences = AppPreferences()
    @Published var lastError: String? = nil
    @Published var statusLog: String = "Ready"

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
        detectWorkspaceIfNeeded()
        applyStartupSelection()
        refreshRunningState()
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

    // MARK: - Lifecycle Actions (Start / Restart / Shut Down)

    func startVM(_ vm: GhostVMConfig) {
        lastError = nil
        runStates[vm.id] = .starting
        statusLog = "Starting \(vm.name) (\(vm.model), \(vm.memoryGB) GB RAM)…"

        let root = workspaceRoot
        Task.detached { [weak self] in
            let ok = Self.launchStack(root: root, vm: vm)
            await MainActor.run {
                guard let self else { return }
                if ok {
                    self.runStates[vm.id] = .running
                    self.statusLog = "\(vm.name) is running"
                } else {
                    self.runStates[vm.id] = .stopped
                    self.lastError = "Failed to start \(vm.name). Verify workspace path (\(root)) and Debian VM image."
                    self.statusLog = "Start failed"
                }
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

    nonisolated private static func launchStack(root: String, vm: GhostVMConfig) -> Bool {
        let bridge = "\(root)/ikernel-bridge"
        let key = "\(root)/tmp/debian_id_ed25519"
        let islandFlag = vm.dynamicIsland == .always ? "--dynamic-island always" : ""
        let script = """
        set -e
        mkdir -p "\(root)/logs" "\(root)/tmp"
        export MACTOUCH_GPU_REGION_SHM="\(root)/tmp/mactouch-gpu-region.bin"
        export MACTOUCH_GPU_SHM="\(root)/tmp/mactouch-gpu-surface-ram.bin"
        if ! pgrep -f "ikernel-bridge/dist/bin/gpu-host" >/dev/null 2>&1; then
          nohup "\(bridge)/dist/bin/gpu-host" --surface-ram 256 tcp:19500 </dev/null >"\(root)/logs/gpu-host-daemon.log" 2>&1 &
          echo $! > "\(root)/tmp/gpu-host.pid"
          sleep 1
        fi
        GUEST_MEM_MB=$(( \(vm.memoryGB) * 1024 )) GUEST_VCPUS=\(vm.vcpus) "\(bridge)/scripts/start-debian-vm.sh" >/dev/null 2>&1 || true
        for _ in $(seq 1 25); do
          if ssh -i "\(key)" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 root@127.0.0.1 'true' 2>/dev/null; then
            break
          fi
          sleep 1
        done
        ssh -i "\(key)" -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 "
          set -e
          mkdir -p /mnt/host /srv/mac-pro
          mountpoint -q /mnt/host || mount -t 9p -o trans=virtio,version=9p2000.L hostbridge /mnt/host
          mountpoint -q /srv/mac-pro || mount -o noatime /dev/vdb /srv/mac-pro
          if [ ! -e /dev/mactouch_region ] && [ -f /root/mactouch_shm/mactouch_shm.ko ]; then
            insmod /root/mactouch_shm/mactouch_shm.ko
          fi
          if ! ss -tlpn | grep -q ':\(vm.panelPort) '; then
            cat << 'SUP' > /tmp/ikernel-supervisor.sh
        #!/bin/sh
        export IDROID_PANEL_BIND=0.0.0.0
        export IDROID_SHM_SCANOUT=1
        export IDROID_GPULINK_SHM=1
        export GHOSTMAC_MODEL='\(vm.model)'
        export GHOSTMAC_CPU_BRAND='\(vm.cpuBrand)'
        export GHOSTMAC_BOARD='\(vm.board)'
        export GHOSTMAC_TARGET_TYPE='\(vm.targetType)'
        export GHOSTMAC_HOSTNAME='\(vm.hostname)'
        MARKER='/srv/mac-pro/ikernel.reboot'
        while true; do
          rm -f \"\\$MARKER\"
          /mnt/host/dist/bin/ikernel-linux-arm64 \\
            --root /srv/mac-pro/root \\
            --gpu tcp:10.0.2.2:19500 \\
            --serial '\(vm.serial)' \\
            --panel '\(vm.panelWidth)x\(vm.panelHeight)@\(vm.panelPPI)' \\
            --touch-rotate 0 \\
            \(islandFlag) \\
            --panel-port \(vm.panelPort) \\
            /sbin/launchd >> /tmp/ikernel-launchd.log 2>&1
          rc=\\$?
          for p in /proc/[0-9]*; do
            [ \"\\$(readlink \"\\$p/exe\" 2>/dev/null)\" = '/mnt/host/dist/bin/ikernel-linux-arm64' ] && kill -9 \"\\${p#/proc/}\" 2>/dev/null || true
          done
          action=''
          [ -f \"\\$MARKER\" ] && action=\\$(tr -d ' \\r\\n' < \"\\$MARKER\")
          rm -f \"\\$MARKER\"
          if [ \"\\$action\" = 'restart' ] || [ \"\\$rc\" -eq 82 ]; then
            sleep 0.5
            continue
          elif [ \"\\$action\" = 'halt' ] || [ \"\\$rc\" -eq 72 ]; then
            sync; poweroff; exit 0
          else
            exit \"\\$rc\"
          fi
        done
        SUP
            chmod +x /tmp/ikernel-supervisor.sh
            : > /tmp/ikernel-launchd.log
            nohup /tmp/ikernel-supervisor.sh </dev/null >/dev/null 2>&1 &
            echo \\$! > /tmp/ikernel-launchd.pid
          fi
        " >/dev/null 2>&1
        """
        return runShell(script) == 0
    }
}
