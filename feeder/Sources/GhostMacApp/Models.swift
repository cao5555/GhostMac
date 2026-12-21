import Foundation

// MARK: - VM Profile & Identity Models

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
            dynamicIsland: .native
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
            dynamicIsland: .off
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
            dynamicIsland: .off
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
            dynamicIsland: .off
        )
    ]
}

struct MacOSReleaseOption: Identifiable, Hashable {
    let id: String
    let title: String
    let build: String
    let globalURL: String
    let cnMirrorURL: String

    static let catalog: [MacOSReleaseOption] = [
        MacOSReleaseOption(
            id: "macos-27.3-beta",
            title: "macOS 27.3 Beta (Golden Gate)",
            build: "26C5047e",
            globalURL: "https://updates.cdn-apple.com/2026FallSeed/fullrestores/082-00001/UniversalMac_27.3_26C5047e_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2026FallSeed/fullrestores/082-00001/UniversalMac_27.3_26C5047e_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-15.3",
            title: "macOS 15.3 (Sequoia)",
            build: "24D60",
            globalURL: "https://updates.cdn-apple.com/2025WinterFCS/fullrestores/072-49068/6B2316F0-39C3-4E53-9C86-6D4D880E9144/UniversalMac_15.3_24D60_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2025WinterFCS/fullrestores/072-49068/6B2316F0-39C3-4E53-9C86-6D4D880E9144/UniversalMac_15.3_24D60_Restore.ipsw"
        ),
        MacOSReleaseOption(
            id: "macos-14.7",
            title: "macOS 14.7 (Sonoma)",
            build: "23H124",
            globalURL: "https://updates.cdn-apple.com/2024SummerFCS/fullrestores/062-78428/99F3D295-7277-4090-AB7D-90C6A6008074/UniversalMac_14.7_23H124_Restore.ipsw",
            cnMirrorURL: "https://updates-http.cdn-apple.com/2024SummerFCS/fullrestores/062-78428/99F3D295-7277-4090-AB7D-90C6A6008074/UniversalMac_14.7_23H124_Restore.ipsw"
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
    var diskImagePath: String
    var panelPort: Int = 27042
    var createdAt: Date = Date()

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
            diskImagePath: diskPath
        )
    }
}

struct AppPreferences: Codable {
    var startupBehavior: StartupBehavior = .lastOpened
    var startupVMId: UUID? = nil
    var lastOpenedVMId: UUID? = nil
    var workspaceRoot: String = ""
}
