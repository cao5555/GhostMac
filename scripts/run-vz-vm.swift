import Foundation
import Virtualization

// Headless macOS Virtualization.framework VM runner (zero host windows).
// Supports:
//   --bundle <dir>          Working copy directory (contains disk.img, aux.img.orig, hardware-model.bin, machine-id.bin)
//   --cpus <n>              CPU count (default 6)
//   --memory-mb <mb>        Guest RAM in MB (fixed 8192)
//   --width <px>            Display width (default 3024)
//   --height <px>           Display height (default 1964)
//   --ppi <ppi>             Display PPI (default 254)
//   --mac <addr>            Fixed NIC MAC address (default 02:da:7c:00:00:01)
//   --provision             Enable macOS 27+ first-boot auto-provisioning (reads MACTOUCH_GUEST_USER / MACTOUCH_GUEST_PASS env)

func die(_ msg: String) -> Never {
    fputs("[run-vz-vm] ERROR: \(msg)\n", stderr)
    exit(1)
}

var bundlePath: String?
var cpus = 6
var memoryMB = 8192
var widthPx = 3024
var heightPx = 1964
var ppi = 254
var macAddrStr = "02:da:7c:00:00:01"
var doProvision = false

var i = 1
let args = CommandLine.arguments
while i < args.count {
    switch args[i] {
    case "--bundle": i += 1; bundlePath = args[i]
    case "--cpus": i += 1; cpus = Int(args[i]) ?? 6
    case "--memory-mb": i += 1; memoryMB = Int(args[i]) ?? 8192
    case "--width": i += 1; widthPx = Int(args[i]) ?? 3024
    case "--height": i += 1; heightPx = Int(args[i]) ?? 1964
    case "--ppi": i += 1; ppi = Int(args[i]) ?? 254
    case "--mac": i += 1; macAddrStr = args[i]
    case "--provision": doProvision = true
    default: die("Unknown argument: \(args[i])")
    }
    i += 1
}

guard let bPath = bundlePath else { die("Missing --bundle <dir>") }
let bURL = URL(fileURLWithPath: bPath, isDirectory: true)
let diskURL = bURL.appendingPathComponent("disk.img")
let auxURL = bURL.appendingPathComponent("aux.img.orig")
let hwURL = bURL.appendingPathComponent("hardware-model.bin")
let idURL = bURL.appendingPathComponent("machine-id.bin")

for u in [diskURL, auxURL, hwURL, idURL] {
    guard FileManager.default.fileExists(atPath: u.path) else {
        die("Missing required file in working bundle: \(u.path)")
    }
}

let hwData = try Data(contentsOf: hwURL)
let idData = try Data(contentsOf: idURL)

guard let hwModel = VZMacHardwareModel(dataRepresentation: hwData), hwModel.isSupported else {
    die("VZMacHardwareModel is invalid or unsupported on this host.")
}
guard let machineId = VZMacMachineIdentifier(dataRepresentation: idData) else {
    die("VZMacMachineIdentifier is invalid.")
}

let platform = VZMacPlatformConfiguration()
platform.hardwareModel = hwModel
platform.machineIdentifier = machineId
platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: auxURL)

let cfg = VZVirtualMachineConfiguration()
cfg.platform = platform
cfg.bootLoader = VZMacOSBootLoader()
cfg.cpuCount = cpus
cfg.memorySize = UInt64(memoryMB) * 1024 * 1024

// Single Built-in Display (zero host windows)
let gfx = VZMacGraphicsDeviceConfiguration()
let disp = VZMacGraphicsDisplayConfiguration(
    widthInPixels: widthPx,
    heightInPixels: heightPx,
    pixelsPerInch: ppi
)
gfx.displays = [disp]
cfg.graphicsDevices = [gfx]

// Storage, entropy, audio, input, NAT network
let diskAtt = try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: false)
cfg.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAtt)]
cfg.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
cfg.keyboards = [VZMacKeyboardConfiguration()]
cfg.pointingDevices = [
    VZMacTrackpadConfiguration(),
    VZUSBScreenCoordinatePointingDeviceConfiguration()
]

let net = VZVirtioNetworkDeviceConfiguration()
net.attachment = VZNATNetworkDeviceAttachment()
if let mac = VZMACAddress(string: macAddrStr) {
    net.macAddress = mac
}
cfg.networkDevices = [net]

try cfg.validate()

final class VMDelegate: NSObject, VZVirtualMachineDelegate {
    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        print("[run-vz-vm] Guest stopped cleanly.")
        fflush(stdout)
        exit(0)
    }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        fputs("[run-vz-vm] Guest stopped with error: \(error)\n", stderr)
        exit(1)
    }
}

let vmQueue = DispatchQueue(label: "dev.mactouch.vz")
let delegate = VMDelegate()
var activeVM: VZVirtualMachine?

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: vmQueue)
let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: vmQueue)
let handleStop: () -> Void = {
    print("[run-vz-vm] Shutdown signal received; requesting guest powerdown...")
    fflush(stdout)
    if let vm = activeVM, vm.canRequestStop {
        do { try vm.requestStop() } catch {
            vm.stop { _ in exit(0) }
        }
    } else {
        exit(0)
    }
}
termSrc.setEventHandler(handler: handleStop)
intSrc.setEventHandler(handler: handleStop)
termSrc.resume()
intSrc.resume()

vmQueue.async {
    let vm = VZVirtualMachine(configuration: cfg, queue: vmQueue)
    vm.delegate = delegate
    activeVM = vm

    let startOpts = VZMacOSVirtualMachineStartOptions()
    if doProvision {
        if #available(macOS 27.0, *) {
            let env = ProcessInfo.processInfo.environment
            let user = env["MACTOUCH_GUEST_USER"] ?? "darwin"
            let pass = env["MACTOUCH_GUEST_PASS"] ?? "darwin"
            let prov = VZMacGuestProvisioningOptions()
            prov.fullName = "Darwin"
            prov.username = user
            prov.password = pass
            prov.logsInAutomatically = true
            prov.enablesRemoteLogin = true
            do {
                try startOpts.setGuestProvisioning(prov)
                print("[run-vz-vm] First-boot auto-provisioning enabled (user=\(user), autoLogin=true, SSH=true).")
            } catch {
                fputs("[run-vz-vm] WARNING: setGuestProvisioningOptions failed: \(error)\n", stderr)
            }
        }
    }

    print("[run-vz-vm] Starting headless macOS VM (cpus=\(cpus), ram=\(memoryMB)MB, display=\(widthPx)x\(heightPx)@\(ppi)ppi, mac=\(macAddrStr))...")
    fflush(stdout)
    vm.start(options: startOpts) { err in
        if let err = err {
            fputs("[run-vz-vm] ERROR starting VM: \(err)\n", stderr)
            exit(1)
        }
        print("[run-vz-vm] VM is RUNNING (headless, zero host windows).")
        fflush(stdout)
    }
}

dispatchMain()
