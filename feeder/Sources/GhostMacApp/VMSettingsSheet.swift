import AppKit
import SwiftUI

final class VMSettingsEditorState: ObservableObject {
    @Published var vm: GhostVMConfig
    init(vm: GhostVMConfig) { self.vm = vm }
}

struct VMSettingsSheet: View {
    @EnvironmentObject var store: VMStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var editor: VMSettingsEditorState

    init(vm: GhostVMConfig) {
        _editor = StateObject(wrappedValue: VMSettingsEditorState(vm: vm))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings — \(editor.vm.name)")
                    .font(.title3.bold())
                Spacer()
                Button("Cancel") { dismiss() }
            }
            .padding()

            Divider()

            Form {
                Section("Resources") {
                    TextField("VM Name", text: $editor.vm.name)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Memory (RAM)")
                            Spacer()
                            Text("\(editor.vm.memoryGB) GB").monospacedDigit().bold()
                        }
                        Slider(
                            value: Binding(get: { Double(editor.vm.memoryGB) }, set: { editor.vm.memoryGB = Int($0) }),
                            in: 4...16,
                            step: 1
                        )
                    }
                    Stepper("CPU Cores: \(editor.vm.vcpus) vCPUs", value: $editor.vm.vcpus, in: 2...12)
                    Stepper("Virtual Disk: \(editor.vm.diskGB) GB", value: $editor.vm.diskGB, in: 32...256, step: 8)
                }

                Section("Disk Image / Rootfs") {
                    HStack {
                        TextField("Disk Image or Rootfs Folder", text: $editor.vm.diskImagePath)
                        Button("Browse…") {
                            let panel = NSOpenPanel()
                            panel.title = "Select Disk Image or Rootfs Folder"
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            let defaultDir = URL(fileURLWithPath: "\(store.workspaceRoot)/vm-base")
                            if FileManager.default.fileExists(atPath: defaultDir.path) {
                                panel.directoryURL = defaultDir
                            }
                            if panel.runModal() == .OK, let url = panel.url {
                                editor.vm.diskImagePath = url.path
                            }
                        }
                    }
                    if editor.vm.isX86VM && editor.vm.diskImagePath.lowercased().hasSuffix("basesystem.dmg") {
                        Text("BaseSystem.dmg is a Recovery image without desktop wallpaper or full apps. When vm-base/catalina-10.15.7-rootfs exists, GhostMac auto-upgrades on launch.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Section("Device-Tree Identity") {
                    let isX86VM = editor.vm.isX86VM
                    LabeledContent("Apply Preset") {
                        Menu {
                            ForEach(IdentityPreset.all) { p in
                                let disabled = (isX86VM && !p.isIntel) || (!isX86VM && p.isIntel)
                                Button {
                                    editor.vm.model = p.model
                                    editor.vm.cpuBrand = p.cpuBrand
                                    editor.vm.board = p.board
                                    editor.vm.targetType = p.targetType
                                    editor.vm.hostname = p.hostname
                                    editor.vm.panelWidth = p.width
                                    editor.vm.panelHeight = p.height
                                    editor.vm.panelPPI = p.ppi
                                    editor.vm.dynamicIsland = p.dynamicIsland
                                } label: {
                                    if p.model == editor.vm.model {
                                        Label(p.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(p.displayName)
                                    }
                                }
                                .disabled(disabled)
                            }
                        } label: {
                            Text(IdentityPreset.all.first(where: { $0.model == editor.vm.model })?.displayName ?? "Custom (\(editor.vm.model))")
                        }
                    }

                    TextField("Model Identifier (hw.model)", text: $editor.vm.model)
                    TextField("CPU Brand (machdep.cpu.brand_string)", text: $editor.vm.cpuBrand)
                    TextField("Board (hw.target)", text: $editor.vm.board)
                    TextField("Serial Number", text: $editor.vm.serial)
                    HStack {
                        TextField("Panel Width", value: $editor.vm.panelWidth, format: .number)
                        TextField("Panel Height", value: $editor.vm.panelHeight, format: .number)
                        TextField("PPI", value: $editor.vm.panelPPI, format: .number)
                    }
                    Picker("Dynamic Island", selection: $editor.vm.dynamicIsland) {
                        ForEach(DynamicIslandMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    Picker("GPU Optimization", selection: $editor.vm.gpuOptimization) {
                        ForEach(GPUOptimizationProfile.allCases) { g in
                            Text(g.label).tag(g)
                        }
                    }
                }

                if editor.vm.isX86VM {
                    Section("x86_64 Binary Translator (Rosetta 2 / FEX)") {
                        let backend = editor.vm.effectiveX86Translator
                        HStack(spacing: 8) {
                            ForEach([X86TranslatorBackend.rosetta, .fex, .auto]) { mode in
                                let title: String = {
                                    switch mode {
                                    case .rosetta: return "Apple Rosetta 2"
                                    case .fex: return "FEX-Emu"
                                    default: return "Auto"
                                    }
                                }()
                                if backend == mode {
                                    Button(title) { editor.vm.x86Translator = mode }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                } else {
                                    Button(title) { editor.vm.x86Translator = mode }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                            Spacer()
                        }
                        Picker(
                            "Translator",
                            selection: Binding(
                                get: { editor.vm.effectiveX86Translator },
                                set: { editor.vm.x86Translator = $0 }
                            )
                        ) {
                            ForEach(X86TranslatorBackend.allCases) { t in
                                Text(t.label).tag(t)
                            }
                        }
                        if backend != .auto && backend != .rosetta {
                            HStack {
                                TextField(
                                    "Translator Binary Path (ARM64 Linux ELF)",
                                    text: Binding(
                                        get: { editor.vm.effectiveCustomTranslatorPath },
                                        set: { editor.vm.customTranslatorPath = $0.isEmpty ? nil : $0 }
                                    )
                                )
                                Button("Browse…") {
                                    let panel = NSOpenPanel()
                                    panel.canChooseFiles = true
                                    panel.canChooseDirectories = false
                                    panel.allowsMultipleSelection = false
                                    panel.prompt = "Select"
                                    if panel.runModal() == .OK, let url = panel.url {
                                        editor.vm.customTranslatorPath = url.path
                                    }
                                }
                            }
                            Text("Provide an AArch64 Linux ELF binary (e.g. FEXInterpreter, a2x, box64, or qemu-x86_64-static) to translate ikernel-linux-x86_64 inside the Linux VM. Leave blank to auto-detect inside the guest VM or third_party/fex/FEXInterpreter.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Diagnostics") {
                    Button {
                        store.exportLogs(for: editor.vm)
                    } label: {
                        Label("Export Logs for This VM (.tar.gz)…", systemImage: "square.and.arrow.up")
                    }
                }

                Section("App Startup Preference") {
                    Picker("On Launch Show", selection: $store.preferences.startupBehavior) {
                        ForEach(StartupBehavior.allCases) { b in
                            Text(b.label).tag(b)
                        }
                    }
                    if store.preferences.startupBehavior == .specificVM {
                        Picker("Startup VM", selection: $store.preferences.startupVMId) {
                            ForEach(store.vms) { item in
                                Text(item.name).tag(Optional(item.id))
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Text("Changes take effect on next VM restart.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save Changes") {
                    store.updateVM(editor.vm)
                    store.savePreferences()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 540, height: 600)
    }
}
