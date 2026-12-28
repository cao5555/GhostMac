import Foundation

// MARK: - VM Profile, Identity & GPU Optimization Models

enum DynamicIslandMode: String, Codable, CaseIterable, Identifiable {
    case native = "native"
    case always = "always"
    case off = "off"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .native: return "Native (Follow Model)"
        case .always: return "Always On"
        case .off: return "Off"
        }
    }
}

enum GPUOptimizationProfile: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case standard = "standard"
    case m6_12c12g = "m6-12c12g"
    case m5Pro15c16g = "m5-pro-15c16g"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto (Detect Host Apple Silicon)"
        case .standard: return "Standard Apple Silicon Metal"
        case .m6_12c12g: return "Apple M6 (12C CPU + 12C GPU Optimized)"
        case .m5Pro15c16g: return "Apple M5 Pro (15C CPU + 16C GPU Reserved)"
        }
    }
}

enum X86TranslatorBackend: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case rosetta = "rosetta"
    case fex = "fex"
    case a2x = "a2x"
    case box64 = "box64"
    case qemu = "qemu"
    case custom = "custom"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto (Rosetta 2 -> FEX / a2x / Box64)"
        case .rosetta: return "Apple Rosetta 2 (macOS <= 27)"
        case .fex: return "FEX-Emu (Open-Source, macOS 28+ Ready)"
        case .a2x: return "a2x (Third-Party Open-Source)"
        case .box64: return "Box64 (Open-Source)"
        case .qemu: return "QEMU User-Mode (Fallback)"
        case .custom: return "Custom Translator Binary…"
        }
    }
}

enum StartupBehavior: String, Codable, CaseIterable, Identifiable {
    case lastOpened = "lastOpened"
    case specificVM = "specificVM"
    case dashboard = "dashboard"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .lastOpened: return "Last Opened VM"
        case .specificVM: return "Specific VM"
        case .dashboard: return "Welcome Dashboard"
        }
    }
}

enum VMRunState: String {
    case stopped = "Stopped"
    case starting = "Starting…"
    case running = "Running"
    case restarting = "Restarting…"
    case stopping = "Stopping…"
}

struct IdentityPreset: Identifiable, Hashable {
    let id: String
    let displayName: String
    let model: String
    let cpuBrand: String
    let board: String
    let targetType: String
    let hostname: String
    let width: Int
    let height: Int
    let ppi: Int
    let dynamicIsland: DynamicIslandMode
    let isIntel: Bool

    static let all: [IdentityPreset] = [
        IdentityPreset(
            id: "mbp14-touch",
            displayName: "MacBook Pro 14\" Touch (M5 Max)",
            model: "Mac17,11",
            cpuBrand: "Apple M5 Max",
            board: "J614AP",
            targetType: "J614",
            hostname: "Mac",
            width: 2560, height: 1708, ppi: 400,
            dynamicIsland: .native,
            isIntel: false
        ),
        IdentityPreset(
            id: "macstudio-m5-ultra",
            displayName: "Mac Studio (M5 Ultra)",
            model: "Mac17,14",
            cpuBrand: "Apple M5 Ultra",
            board: "J675dAP",
            targetType: "J675d",
            hostname: "Mac-Studio",
            width: 3840, height: 2160, ppi: 218,
            dynamicIsland: .off,
            isIntel: false
        ),
        IdentityPreset(
            id: "mbp14-m1-pro",
            displayName: "MacBook Pro 14\" (M1 Pro)",
            model: "MacBookPro18,3",
            cpuBrand: "Apple M1 Pro",
            board: "J314sAP",
            targetType: "J314s",
            hostname: "MacBook-Pro",
            width: 3024, height: 1964, ppi: 254,
            dynamicIsland: .off,
            isIntel: false
        ),
        IdentityPreset(
            id: "macstudio-m2-ultra",
            displayName: "Mac Studio (M2 Ultra)",
            model: "Mac14,14",
            cpuBrand: "Apple M2 Ultra",
            board: "J475dAP",
            targetType: "J475d",
            hostname: "Mac-Studio",
            width: 3840, height: 2160, ppi: 218,
            dynamicIsland: .off,
            isIntel: false
        ),
        IdentityPreset(
            id: "mba13-notchless",
            displayName: "MacBook Air 13\" Notchless (M1)",
            model: "MacBookAir10,1",
            cpuBrand: "Apple M1",
            board: "J313AP",
            targetType: "J313",
            hostname: "MacBook-Air",
            width: 2560, height: 1600, ppi: 227,
            dynamicIsland: .off,
            isIntel: false
        ),
        IdentityPreset(
            id: "mbp16-xdr",
            displayName: "MacBook Pro 16\" XDR (M4 Max)",
            model: "Mac16,5",
            cpuBrand: "Apple M4 Max",
            board: "J616AP",
            targetType: "J616",
            hostname: "MacBook-Pro",
            width: 3456, height: 2234, ppi: 254,
            dynamicIsland: .off,
            isIntel: false
        ),
        IdentityPreset(
            id: "imac-4k",
            displayName: "iMac 24\" 4K 16:9 (M3)",
            model: "iMac21,1",
            cpuBrand: "Apple M3",
            board: "J456AP",
            targetType: "J456",
            hostname: "iMac",
            width: 3840, height: 2160, ppi: 218,
            dynamicIsland: .off,
            isIntel: false
        ),
        IdentityPreset(
            id: "mbp16-catalina-i9",
            displayName: "MacBook Pro 16\" Intel i9-9980HK (x86_64)",
            model: "MacBookPro16,1",
            cpuBrand: "Intel(R) Core(TM) i9-9980HK CPU @ 2.40GHz",
            board: "Mac-E1008331FDC96864",
            targetType: "J152f",
            hostname: "MacBook-Pro-Intel",
            width: 3072, height: 1920, ppi: 226,
            dynamicIsland: .off,
            isIntel: true
        ),
        IdentityPreset(
            id: "macpro71-xeon",
            displayName: "Mac Pro 7,1 Intel Xeon W-3275M (x86_64)",
            model: "MacPro7,1",
            cpuBrand: "Intel(R) Xeon(R) W-3275M CPU @ 2.50GHz",
            board: "Mac-27AD2F918AE68F61",
            targetType: "J160",
            hostname: "Mac-Pro-Intel",
            width: 3840, height: 2160, ppi: 218,
            dynamicIsland: .off,
            isIntel: true
        ),
        IdentityPreset(
            id: "imac202-i9",
            displayName: "iMac 27\" 5K Intel i9-10910 (x86_64)",
            model: "iMac20,2",
            cpuBrand: "Intel(R) Core(TM) i9-10910 CPU @ 3.60GHz",
            board: "Mac-AF89B6D9451A490B",
            targetType: "J185f",
            hostname: "iMac-Intel",
            width: 2560, height: 1440, ppi: 218,
            dynamicIsland: .off,
            isIntel: true
        )
    ]
}

struct MacOSReleaseOption: Identifiable, Hashable {
    let id: String
    let title: String
    let build: String
    let globalURL: String
    let cnMirrorURL: String

    var isX86Only: Bool {
        id.contains("10.15") || id.contains("10.14") || id.contains("x86")
    }

    static let catalog: [MacOSReleaseOption] = [
        MacOSReleaseOption(
            id: "macos-27.3-beta",
            title: "macOS 27.3 Beta (Golden Gate)",
            build: "26C5047e",
            globalURL: "https://updates.cdn-apple.com/2026FallSeed/fullrestores/082-00001/UniversalMac_27.3_26C5047e_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2026FallSeed/fullrestores/082-00001/UniversalMac_27.3_26C5047e_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-26.2-tahoe",
            title: "macOS 26.2 (Tahoe)",
            build: "25C56",
            globalURL: "https://updates.cdn-apple.com/2025WinterFCS/fullrestores/082-26200/UniversalMac_26.2_25C56_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2025WinterFCS/fullrestores/082-26200/UniversalMac_26.2_25C56_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-15.3-sequoia",
            title: "macOS 15.3 (Sequoia)",
            build: "24D60",
            globalURL: "https://updates.cdn-apple.com/2025WinterFCS/fullrestores/072-49068/6B2316F0-39C3-4E53-9C86-6D4D880E9144/UniversalMac_15.3_24D60_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2025WinterFCS/fullrestores/072-49068/6B2316F0-39C3-4E53-9C86-6D4D880E9144/UniversalMac_15.3_24D60_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-14.7-sonoma",
            title: "macOS 14.7 (Sonoma)",
            build: "23H124",
            globalURL: "https://updates.cdn-apple.com/2024SummerFCS/fullrestores/062-78428/99F3D295-7277-4090-AB7D-90C6A6008074/UniversalMac_14.7_23H124_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2024SummerFCS/fullrestores/062-78428/99F3D295-7277-4090-AB7D-90C6A6008074/UniversalMac_14.7_23H124_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-12.7.6-monterey",
            title: "macOS 12.7.6 (Monterey)",
            build: "21H1320",
            globalURL: "https://updates.cdn-apple.com/2024SummerFCS/fullrestores/062-21899/626F8B1A-8E5D-4B54-A769-88B2E0D4B633/UniversalMac_12.7.6_21H1320_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2024SummerFCS/fullrestores/062-21899/626F8B1A-8E5D-4B54-A769-88B2E0D4B633/UniversalMac_12.7.6_21H1320_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-11.7.10-bigsur",
            title: "macOS 11.7.10 (Big Sur)",
            build: "20G1427",
            globalURL: "https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-45246/7C4F8D1B-49A1-4430-B5C1-98F5D4E8E02C/UniversalMac_11.7.10_20G1427_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2023FallFCS/fullrestores/042-45246/7C4F8D1B-49A1-4430-B5C1-98F5D4E8E02C/UniversalMac_11.7.10_20G1427_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-10.15-catalina-x86",
            title: "macOS 10.15.7 (Catalina — x86_64 Experimental · Rosetta 2 / FEX)",
            build: "19H2026",
            globalURL: "https://swcdn.apple.com/content/downloads/56/14/001-68446-A_6243289226/5555/InstallESDDmg.pkg",
            cnMirrorURL: "https://swcdn.apple.com/content/downloads/56/14/001-68446-A_6243289226/5555/InstallESDDmg.pkg"
        ),
        MacOSReleaseOption(
            id: "macos-10.14-mojave-x86",
            title: "macOS 10.14.6 (Mojave — x86_64 Experimental)",
            build: "18G9323",
            globalURL: "https://swcdn.apple.com/content/downloads/17/32/061-26589-A_8642123456/InstallESDDmg.pkg",
            cnMirrorURL: "https://swcdn.apple.com/content/downloads/17/32/061-26589-A_8642123456/InstallESDDmg.pkg"
        )
    ]
}

struct GhostVMConfig: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var macOSVersion: String
    var macOSBuild: String
    var model: String
    var cpuBrand: String
    var board: String
    var targetType: String
    var hostname: String
    var serial: String
    var memoryGB: Int
    var diskGB: Int
    var vcpus: Int
    var panelWidth: Int
    var panelHeight: Int
    var panelPPI: Int
    var dynamicIsland: DynamicIslandMode
    var gpuOptimization: GPUOptimizationProfile = .auto
    var x86Translator: X86TranslatorBackend? = nil
    var customTranslatorPath: String? = nil
    var diskImagePath: String
    var panelPort: Int = 27042
    var createdAt: Date = Date()

    var effectiveX86Translator: X86TranslatorBackend {
        x86Translator ?? .auto
    }

    var effectiveCustomTranslatorPath: String {
        customTranslatorPath ?? ""
    }

    var isX86VM: Bool {
        let lower = macOSVersion.lowercased()
        return lower.contains("10.15") || lower.contains("10.14") || lower.contains("catalina") || lower.contains("mojave") || lower.contains("x86_64") || cpuBrand.contains("Intel")
    }

    static func defaultTouchMac(diskPath: String = "") -> GhostVMConfig {
        GhostVMConfig(
            name: "MacBook Pro 14\" Touch",
            macOSVersion: "macOS 27.3 Beta",
            macOSBuild: "26C5047e",
            model: "Mac17,11",
            cpuBrand: "Apple M5 Max",
            board: "J614AP",
            targetType: "J614",
            hostname: "Mac",
            serial: "C02MAC00IDRD",
            memoryGB: 8,
            diskGB: 32,
            vcpus: 6,
            panelWidth: 2560,
            panelHeight: 1708,
            panelPPI: 400,
            dynamicIsland: .native,
            gpuOptimization: .auto,
            diskImagePath: diskPath
        )
    }
}

struct AppPreferences: Codable {
    var startupBehavior: StartupBehavior = .lastOpened
    var startupVMId: UUID? = nil
    var lastOpenedVMId: UUID? = nil
    var workspaceRoot: String = ""
    var hideMouseShortcutTip: Bool = false
    var hideCursorUntilPointerOnTouchMac: Bool = true
}
