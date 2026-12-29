import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ImageSourceMode: String, CaseIterable, Identifiable {
    case local = "Use Local Disk / IPSW"
    case download = "Download macOS Image (Multi-Threaded CDN)"
    var id: String { rawValue }
}

final class CreateVMFormState: ObservableObject {
    @Published var name = "MacBook Pro 14\" Touch"
    @Published var selectedRelease = MacOSReleaseOption.catalog[0]
    @Published var selectedPreset = IdentityPreset.all[0]

    @Published var model = IdentityPreset.all[0].model
    @Published var cpuBrand = IdentityPreset.all[0].cpuBrand
    @Published var board = IdentityPreset.all[0].board
    @Published var targetType = IdentityPreset.all[0].targetType
    @Published var hostname = IdentityPreset.all[0].hostname
    @Published var serial = "C02MAC00IDRD"
    @Published var panelWidth = IdentityPreset.all[0].width
    @Published var panelHeight = IdentityPreset.all[0].height
    @Published var panelPPI = IdentityPreset.all[0].ppi
    @Published var dynamicIsland = IdentityPreset.all[0].dynamicIsland
    @Published var gpuOptimization: GPUOptimizationProfile = .auto
    @Published var x86Translator: X86TranslatorBackend = .auto
    @Published var customTranslatorPath: String = ""

    @Published var memoryGB: Double = 8
    @Published var diskGB: Double = 32
    @Published var vcpus: Int = 6

    @Published var imageMode: ImageSourceMode = .local
    @Published var diskStorageFolder: String = ""
    @Published var localImagePath: String = ""
    @Published var detectedImageNote: String = ""
    @Published var customDownloadURL: String = ""
    @Published var downloadThreads: Int = 8

    func applyPreset(_ p: IdentityPreset) {
        selectedPreset = p
        model = p.model
        cpuBrand = p.cpuBrand
        board = p.board
        targetType = p.targetType
        hostname = p.hostname
        panelWidth = p.width
        panelHeight = p.height
        panelPPI = p.ppi
        dynamicIsland = p.dynamicIsland
        name = p.displayName
        // Keep macOS release compatible with selected architecture
        if p.isIntel && !selectedRelease.isX86Only {
            if let cat = MacOSReleaseOption.catalog.first(where: { $0.id == "macos-10.15-catalina-x86" }) {
                selectedRelease = cat
            }
            if memoryGB > 6 { memoryGB = 4 }
        } else if !p.isIntel && selectedRelease.isX86Only {
            selectedRelease = MacOSReleaseOption.catalog[0]
        }
    }

    func applyRelease(_ rel: MacOSReleaseOption) {
        selectedRelease = rel
        if rel.isX86Only && !selectedPreset.isIntel {
            if let intel = IdentityPreset.all.first(where: { $0.isIntel }) {
                applyPreset(intel)
            }
        } else if !rel.isX86Only && selectedPreset.isIntel {
            if let arm = IdentityPreset.all.first(where: { !$0.isIntel }) {
                applyPreset(arm)
            }
        }
    }

    func detectAndApplyImage(path: String) {
        localImagePath = path
        let url = URL(fileURLWithPath: path)
        let lower = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if lower.contains("catalina") || lower.contains("10.15") || (ext == "dmg" && lower.contains("basesystem")) {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id == "macos-10.15-catalina-x86" }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 10.15.7 Catalina (Intel x86_64 Rosetta 2) — Apple Silicon identities disabled"
            }
        } else if lower.contains("mojave") || lower.contains("10.14") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id == "macos-10.14-mojave-x86" }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 10.14.6 Mojave (Intel x86_64 Rosetta 2) — Apple Silicon identities disabled"
            }
        } else if lower.contains("27.3") || lower.contains("goldengate") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id.contains("27.3") }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 27.3 Beta (Apple Silicon ARM64)"
            }
        } else if lower.contains("26.") || lower.contains("tahoe") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id.contains("26.2") }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 26.2 Tahoe (Apple Silicon ARM64)"
            }
        } else if lower.contains("15.") || lower.contains("sequoia") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id.contains("15.3") }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 15.3 Sequoia (Apple Silicon ARM64)"
            }
        } else if lower.contains("14.") || lower.contains("sonoma") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id.contains("14.7") }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 14.7 Sonoma (Apple Silicon ARM64)"
            }
        } else if lower.contains("12.") || lower.contains("monterey") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id.contains("12.7") }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 12.7.6 Monterey (Apple Silicon ARM64)"
            }
        } else if lower.contains("11.") || lower.contains("bigsur") || lower.contains("big_sur") {
            if let rel = MacOSReleaseOption.catalog.first(where: { $0.id.contains("11.7") }) {
                applyRelease(rel)
                detectedImageNote = "Auto-detected: macOS 11.7.10 Big Sur (Apple Silicon ARM64)"
            }
        } else if ext == "img" || ext == "ipsw" {
            detectedImageNote = "Detected local macOS image (\(url.lastPathComponent))"
        } else {
            detectedImageNote = ""
        }
    }
}

struct CreateVMSheet: View {
    @EnvironmentObject var store: VMStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var downloader = MultiThreadDownloader()
    @StateObject private var form = CreateVMFormState()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create Virtual Machine")
                        .font(.title2.bold())
                    Text("Configure hardware identity, resources, and macOS disk image")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    downloader.cancel()
                    dismiss()
                }
            }
            .padding()

            Divider()

            Form {
                Section("General & macOS Version") {
                    TextField("VM Name", text: $form.name)
                    LabeledContent("macOS Version") {
                        Menu {
                            ForEach(MacOSReleaseOption.catalog) { rel in
                                let disabledForAppleSilicon = !form.selectedPreset.isIntel && rel.isX86Only
                                Button {
                                    form.applyRelease(rel)
                                } label: {
                                    if rel == form.selectedRelease {
                                        Label("\(rel.title) (\(rel.build))", systemImage: "checkmark")
                                    } else {
                                        Text("\(rel.title) (\(rel.build))")
                                    }
                                }
                                .disabled(disabledForAppleSilicon)
                            }
                        } label: {
                            Text("\(form.selectedRelease.title) (\(form.selectedRelease.build))")
                        }
                    }
                    if !form.selectedPreset.isIntel {
                        Text("Apple Silicon Mac selected — macOS 10.15 and earlier are greyed out. Select an Intel Mac identity or a 10.15 image to enable x86_64 macOS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Hardware Resources") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Memory (RAM)")
                            Spacer()
                            Text("\(Int(form.memoryGB)) GB").monospacedDigit().bold()
                        }
                        Slider(value: $form.memoryGB, in: 4...16, step: 1)
                        if Int(form.memoryGB) > 8 {
                            Text("Tip: On a 16 GB Mac host, 8 GB guest RAM is recommended.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Virtual Disk Size")
                            Spacer()
                            Text("\(Int(form.diskGB)) GB").monospacedDigit().bold()
                        }
                        Slider(value: $form.diskGB, in: 32...256, step: 8)
                    }

                    Stepper("CPU Cores: \(form.vcpus) vCPUs", value: $form.vcpus, in: 2...12)
                }

                Section("Device-Tree & Hardware Identity") {
                    LabeledContent("Identity Preset") {
                        Menu {
                            ForEach(IdentityPreset.all) { preset in
                                let disabledForX86 = form.selectedRelease.isX86Only && !preset.isIntel
                                Button {
                                    form.applyPreset(preset)
                                } label: {
                                    if preset == form.selectedPreset {
                                        Label(preset.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(preset.displayName)
                                    }
                                }
                                .disabled(disabledForX86)
                            }
                        } label: {
                            Text(form.selectedPreset.displayName)
                        }
                    }
                    if form.selectedRelease.isX86Only {
                        Text("macOS 10.15 or earlier selected — Apple Silicon Mac identities are greyed out (Intel Mac required).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        TextField("Model ID", text: $form.model)
                        TextField("CPU Brand", text: $form.cpuBrand)
                    }
                    HStack {
                        TextField("Board", text: $form.board)
                        TextField("Serial", text: $form.serial)
                    }
                    HStack {
                        TextField("Width", value: $form.panelWidth, format: .number)
                        TextField("Height", value: $form.panelHeight, format: .number)
                        TextField("PPI", value: $form.panelPPI, format: .number)
                    }
                    Picker("Dynamic Island", selection: $form.dynamicIsland) {
                        ForEach(DynamicIslandMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    Picker("GPU Optimization", selection: $form.gpuOptimization) {
                        ForEach(GPUOptimizationProfile.allCases) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }
                }

                if form.selectedRelease.isX86Only || form.selectedPreset.isIntel {
                    Section("x86_64 Binary Translator (Rosetta 2 / FEX)") {
                        HStack(spacing: 8) {
                            ForEach([X86TranslatorBackend.rosetta, .fex, .auto]) { mode in
                                let title: String = {
                                    switch mode {
                                    case .rosetta: return "Apple Rosetta 2"
                                    case .fex: return "FEX-Emu"
                                    default: return "Auto"
                                    }
                                }()
                                if form.x86Translator == mode {
                                    Button(title) { form.x86Translator = mode }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                } else {
                                    Button(title) { form.x86Translator = mode }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                            Spacer()
                        }
                        Picker("Translator", selection: $form.x86Translator) {
                            ForEach(X86TranslatorBackend.allCases) { t in
                                Text(t.label).tag(t)
                            }
                        }
                        if form.x86Translator != .auto && form.x86Translator != .rosetta {
                            HStack {
                                TextField("Translator Binary Path (ARM64 Linux ELF)", text: $form.customTranslatorPath)
                                Button("Browse…") { pickTranslatorBinary() }
                            }
                            Text("Provide an AArch64 Linux ELF binary (e.g. FEXInterpreter, a2x, box64, or qemu-x86_64-static). Leave blank to auto-detect inside the guest VM or third_party/fex/FEXInterpreter.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Disk Image / IPSW Source") {
                    HStack {
                        TextField("VM Disk Storage Folder (choose folder)", text: $form.diskStorageFolder)
                        Button("Choose Folder…") { pickStorageFolder() }
                    }

                    Picker("Source", selection: $form.imageMode) {
                        ForEach(ImageSourceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if form.imageMode == .local {
                        HStack {
                            TextField("Path to .dmg / .img / .ipsw (auto-detects macOS & architecture)", text: $form.localImagePath)
                                .onSubmit {
                                    if !form.localImagePath.isEmpty {
                                        form.detectAndApplyImage(path: form.localImagePath)
                                    }
                                }
                            Button("Browse…") { pickLocalImage() }
                        }
                        if !form.detectedImageNote.isEmpty {
                            Text(form.detectedImageNote)
                                .font(.caption)
                                .foregroundStyle(.blue)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "globe")
                                    .foregroundStyle(.blue)
                                Text("Detected Region CDN: \(downloader.selectedCDNLabel)")
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Button("Re-detect IP") {
                                    Task { await downloader.detectRegion() }
                                }
                                .controlSize(.small)
                            }

                            TextField("Override URL (optional — leave blank for auto CDN)", text: $form.customDownloadURL)
                            Stepper("Download Threads: \(form.downloadThreads)", value: $form.downloadThreads, in: 1...16)

                            if downloader.isDownloading || downloader.progress > 0 {
                                ProgressView(value: downloader.progress)
                                HStack {
                                    Text(downloader.statusText).font(.caption)
                                    Spacer()
                                    if downloader.totalBytes > 0 {
                                        Text(String(format: "%.1f%% • %.1f MB/s", downloader.progress * 100, downloader.speedMBps))
                                            .font(.caption.monospacedDigit())
                                    }
                                }
                            }
                            if let err = downloader.errorMessage {
                                Text(err).font(.caption).foregroundStyle(.red)
                            }

                            HStack {
                                Button(downloader.isDownloading ? "Cancel Download" : "Start Multi-Threaded Download") {
                                    if downloader.isDownloading {
                                        downloader.cancel()
                                    } else {
                                        let url = downloader.preferredURL(for: form.selectedRelease, customURL: form.customDownloadURL)
                                        let baseDir = form.diskStorageFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            ? "\(store.workspaceRoot)/downloads"
                                            : form.diskStorageFolder
                                        let ext = url.hasSuffix(".pkg") ? "pkg" : (url.hasSuffix(".dmg") ? "dmg" : "ipsw")
                                        let dst = URL(fileURLWithPath: baseDir)
                                            .appendingPathComponent("\(form.selectedRelease.id).\(ext)")
                                        downloader.startDownload(urlString: url, destination: dst, threadCount: form.downloadThreads) { savedURL in
                                            form.localImagePath = savedURL.path
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Create Virtual Machine") {
                    let vmName = form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? form.model : form.name
                    var finalDiskPath = form.localImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let folder = form.diskStorageFolder.trimmingCharacters(in: .whitespacesAndNewlines)
                    if form.selectedRelease.id == "macos-10.15-catalina-x86",
                       (finalDiskPath.isEmpty || finalDiskPath.lowercased().hasSuffix("basesystem.dmg")),
                       let fullRootfs = VMStore.fullCatalinaRootfsPath(root: store.workspaceRoot) {
                        finalDiskPath = fullRootfs
                    } else if finalDiskPath.isEmpty && !folder.isEmpty {
                        let slug = vmName
                            .replacingOccurrences(of: " ", with: "-")
                            .replacingOccurrences(of: "\"", with: "")
                            .replacingOccurrences(of: "/", with: "-")
                        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        let newImgPath = URL(fileURLWithPath: folder).appendingPathComponent("\(slug).img").path
                        if !FileManager.default.fileExists(atPath: newImgPath) {
                            FileManager.default.createFile(atPath: newImgPath, contents: nil)
                            if let fh = FileHandle(forWritingAtPath: newImgPath) {
                                try? fh.truncate(atOffset: UInt64(Int(form.diskGB)) * 1024 * 1024 * 1024)
                                try? fh.close()
                            }
                        }
                        finalDiskPath = newImgPath
                    }
                    let isX86New = form.selectedRelease.isX86Only || form.selectedPreset.isIntel
                    let trimmedTranslatorBin = form.customTranslatorPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let vm = GhostVMConfig(
                        name: vmName,
                        macOSVersion: form.selectedRelease.title,
                        macOSBuild: form.selectedRelease.build,
                        model: form.model,
                        cpuBrand: form.cpuBrand,
                        board: form.board,
                        targetType: form.targetType,
                        hostname: form.hostname,
                        serial: form.serial,
                        memoryGB: Int(form.memoryGB),
                        diskGB: Int(form.diskGB),
                        vcpus: form.vcpus,
                        panelWidth: form.panelWidth,
                        panelHeight: form.panelHeight,
                        panelPPI: form.panelPPI,
                        dynamicIsland: form.dynamicIsland,
                        gpuOptimization: form.gpuOptimization,
                        x86Translator: isX86New ? form.x86Translator : nil,
                        customTranslatorPath: (isX86New && form.x86Translator != .rosetta && !trimmedTranslatorBin.isEmpty) ? trimmedTranslatorBin : nil,
                        diskImagePath: finalDiskPath
                    )
                    store.addVM(vm)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(downloader.isDownloading)
            }
            .padding()
        }
        .frame(width: 640, height: 680)
        .task {
            if form.diskStorageFolder.isEmpty {
                form.diskStorageFolder = "\(store.workspaceRoot)/vm-copies"
            }
            await downloader.detectRegion()
        }
    }

    private func pickStorageFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select VM Disk Storage Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !form.diskStorageFolder.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: form.diskStorageFolder)
        }
        if panel.runModal() == .OK, let url = panel.url {
            form.diskStorageFolder = url.path
        }
    }

    private func pickLocalImage() {
        let panel = NSOpenPanel()
        panel.title = "Select Local macOS Disk Image or IPSW"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let downloadsDir = URL(fileURLWithPath: "\(store.workspaceRoot)/downloads")
        if FileManager.default.fileExists(atPath: downloadsDir.path) {
            panel.directoryURL = downloadsDir
        }
        if panel.runModal() == .OK, let url = panel.url {
            form.detectAndApplyImage(path: url.path)
        }
    }

    private func pickTranslatorBinary() {
        let panel = NSOpenPanel()
        panel.title = "Select ARM64 Linux ELF Translator Binary"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        if panel.runModal() == .OK, let url = panel.url {
            form.customTranslatorPath = url.path
        }
    }
}
