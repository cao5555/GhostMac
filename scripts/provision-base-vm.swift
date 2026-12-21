import Foundation
import Virtualization

// Provisions a clean macOS vmapple base VM bundle using Apple's Virtualization.framework:
//   - disk.img (sparse raw disk)
//   - aux.img.orig (VZMacAuxiliaryStorage)
//   - aux.img.trimmed (trimmed for QEMU vmapple: dd bs=16384 skip=1)
//   - hardware-model.bin, machine-id.bin, ecid.txt
//   - manifest.sha256

func usage() -> Never {
    fputs("Usage: provision-base-vm --ipsw <path> --out <dir> [--disk-gb 64]\n", stderr)
    exit(2)
}

var ipswPath: String?
var outDirPath: String?
var diskGB: UInt64 = 64

var idx = 1
let args = CommandLine.arguments
while idx < args.count {
    switch args[idx] {
    case "--ipsw":
        idx += 1; guard idx < args.count else { usage() }; ipswPath = args[idx]
    case "--out":
        idx += 1; guard idx < args.count else { usage() }; outDirPath = args[idx]
    case "--disk-gb":
        idx += 1; guard idx < args.count, let g = UInt64(args[idx]) else { usage() }; diskGB = g
    default:
        usage()
    }
    idx += 1
}

guard let ipswStr = ipswPath, let outStr = outDirPath else { usage() }
let ipswURL = URL(fileURLWithPath: ipswStr)
let outURL = URL(fileURLWithPath: outStr, isDirectory: true)
let fm = FileManager.default

try fm.createDirectory(at: outURL, withIntermediateDirectories: true)

let diskURL = outURL.appendingPathComponent("disk.img")
let auxOrigURL = outURL.appendingPathComponent("aux.img.orig")
let hwModelURL = outURL.appendingPathComponent("hardware-model.bin")
let machineIdURL = outURL.appendingPathComponent("machine-id.bin")
let ecidURL = outURL.appendingPathComponent("ecid.txt")

print("[provision] Loading restore image: \(ipswURL.path)")
let loadSem = DispatchSemaphore(value: 0)
var loadedImage: VZMacOSRestoreImage?
var loadErr: Error?

VZMacOSRestoreImage.load(from: ipswURL) { result in
    switch result {
    case .success(let img): loadedImage = img
    case .failure(let err): loadErr = err
    }
    loadSem.signal()
}
loadSem.wait()

if let err = loadErr {
    fputs("[provision] ERROR loading IPSW: \(err)\n", stderr)
    exit(1)
}
guard let restoreImage = loadedImage,
      let macOSConfig = restoreImage.mostFeaturefulSupportedConfiguration else {
    fputs("[provision] ERROR: No supported VZMacOSConfigurationRequirements in IPSW.\n", stderr)
    exit(1)
}

print("[provision] IPSW build=\(restoreImage.buildVersion) minCPU=\(macOSConfig.minimumSupportedCPUCount) minRAM=\(macOSConfig.minimumSupportedMemorySize / (1024*1024))MB")

// Create sparse raw disk image
if !fm.fileExists(atPath: diskURL.path) {
    fm.createFile(atPath: diskURL.path, contents: nil)
    let fh = try FileHandle(forWritingTo: diskURL)
    try fh.truncate(atOffset: diskGB * 1024 * 1024 * 1024)
    try fh.close()
    print("[provision] Created sparse \(diskGB) GB disk: \(diskURL.path)")
}

let platform = VZMacPlatformConfiguration()
platform.hardwareModel = macOSConfig.hardwareModel
platform.machineIdentifier = VZMacMachineIdentifier()
platform.auxiliaryStorage = try VZMacAuxiliaryStorage(
    creatingStorageAt: auxOrigURL,
    hardwareModel: macOSConfig.hardwareModel,
    options: [.allowOverwrite]
)

try platform.hardwareModel.dataRepresentation.write(to: hwModelURL)
try platform.machineIdentifier.dataRepresentation.write(to: machineIdURL)

// Extract ECID for QEMU -M vmapple,uuid=<ecid>
if let plist = try PropertyListSerialization.propertyList(
    from: platform.machineIdentifier.dataRepresentation,
    options: [],
    format: nil
) as? [String: Any], let ecidNum = plist["ECID"] as? NSNumber {
    let ecidStr = String(ecidNum.uint64Value)
    try (ecidStr + "\n").write(to: ecidURL, atomically: true, encoding: .utf8)
    print("[provision] Extracted ECID: \(ecidStr)")
} else {
    fputs("[provision] WARNING: Could not extract ECID from machineIdentifier plist.\n", stderr)
}

let vmConfig = VZVirtualMachineConfiguration()
vmConfig.platform = platform
vmConfig.bootLoader = VZMacOSBootLoader()
vmConfig.cpuCount = max(4, macOSConfig.minimumSupportedCPUCount)
vmConfig.memorySize = max(8 * 1024 * 1024 * 1024, macOSConfig.minimumSupportedMemorySize)

let graphics = VZMacGraphicsDeviceConfiguration()
graphics.displays = [
    VZMacGraphicsDisplayConfiguration(widthInPixels: 3024, heightInPixels: 1964, pixelsPerInch: 254)
]
vmConfig.graphicsDevices = [graphics]

let diskAttachment = try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: false)
vmConfig.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAttachment)]
vmConfig.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
vmConfig.networkDevices = [VZVirtioNetworkDeviceConfiguration()]

try vmConfig.validate()

let vmQueue = DispatchQueue(label: "dev.mactouch.provision")
let installSem = DispatchSemaphore(value: 0)
var installErr: Error?
var progressObs: NSKeyValueObservation?
var lastPct = -1

vmQueue.async {
    let vm = VZVirtualMachine(configuration: vmConfig, queue: vmQueue)
    let installer = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: ipswURL)

    progressObs = installer.progress.observe(\.fractionCompleted, options: [.new]) { prog, _ in
        let pct = Int(prog.fractionCompleted * 100.0)
        if pct >= lastPct + 5 || pct == 100 {
            lastPct = pct
            print("[provision] Installing macOS... \(pct)%")
            fflush(stdout)
        }
    }

    installer.install { result in
        if case .failure(let err) = result {
            installErr = err
        }
        installSem.signal()
    }
}

installSem.wait()
progressObs?.invalidate()

if let err = installErr {
    fputs("[provision] ERROR installing macOS: \(err)\n", stderr)
    exit(1)
}

print("[provision] macOS installation complete!")
