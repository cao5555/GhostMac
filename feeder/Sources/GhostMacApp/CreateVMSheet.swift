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

    @Published var memoryGB: Double = 8
    @Published var diskGB: Double = 32
    @Published var vcpus: Int = 6

    @Published var imageMode: ImageSourceMode = .local
    @Published var diskStorageFolder: String = ""
    @Published var localImagePath: String = ""
    @Published var customDownloadURL: String = ""
    @Published var downloadThreads: Int = 8

    func applyPreset(_ p: IdentityPreset) {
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
                    Picker("macOS Version", selection: $form.selectedRelease) {
                        ForEach(MacOSReleaseOption.catalog) { rel in
                            Text("\(rel.title) (\(rel.build))").tag(rel)
                        }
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
                    Picker("Identity Preset", selection: $form.selectedPreset) {
                        ForEach(IdentityPreset.all) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .onChange(of: form.selectedPreset) { _, p in
                        form.applyPreset(p)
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
                            TextField("Path to .img / .ipsw (optional: uses default rootfs if blank)", text: $form.localImagePath)
                            Button("Browse…") { pickLocalImage() }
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
                    if finalDiskPath.isEmpty && !folder.isEmpty {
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
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.data, .diskImage]
        if panel.runModal() == .OK, let url = panel.url {
            form.localImagePath = url.path
        }
    }
}
