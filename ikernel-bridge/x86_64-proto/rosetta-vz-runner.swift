// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.4): Native Apple Virtualization.framework + Linux Rosetta 2 Launcher
//
// Boots an ARM64 Linux VM with VZLinuxRosettaDirectoryShare ("rosetta") mounted via virtiofs
// so `ikernel-linux-x86_64` and macOS 10.13-10.15 (Catalina/Mojave) x86_64 binaries execute
// under Apple's native Linux Rosetta 2 JIT (~70-85% native speed) instead of qemu-x86_64.

import Foundation
import Virtualization

final class VMDelegate: NSObject, VZVirtualMachineDelegate {
    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        fputs("[rosetta-vz] Guest stopped cleanly.\n", stderr)
        exit(0)
    }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        fputs("[rosetta-vz] Guest stopped with error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

func usage() -> Never {
    fputs("Usage: rosetta-vz-runner --disk <raw.img> [--kernel <vmlinuz> --initrd <initrd> --cmdline <args>] [--share <host_dir>] [--ro-share <tag:dir>] [--cpus N] [--ram-gb N] [--no-rosetta] [--check]\n", stderr)
    exit(2)
}

var diskPath: String?
var kernelPath: String?
var initrdPath: String?
var cmdline = "console=hvc0 root=/dev/vda1 rw"
var sharePath: String?
var roShares: [(String, String)] = []
var cpus = 4
var ramGB = 4
var checkOnly = false
var disableRosetta = false

var i = 1
let args = CommandLine.arguments
while i < args.count {
    switch args[i] {
    case "--check": checkOnly = true; i += 1
    case "--no-rosetta": disableRosetta = true; i += 1
    case "--disk": guard i + 1 < args.count else { usage() }; diskPath = args[i + 1]; i += 2
    case "--kernel": guard i + 1 < args.count else { usage() }; kernelPath = args[i + 1]; i += 2
    case "--initrd": guard i + 1 < args.count else { usage() }; initrdPath = args[i + 1]; i += 2
    case "--cmdline": guard i + 1 < args.count else { usage() }; cmdline = args[i + 1]; i += 2
    case "--share": guard i + 1 < args.count else { usage() }; sharePath = args[i + 1]; i += 2
    case "--ro-share":
        guard i + 1 < args.count else { usage() }
        let parts = args[i + 1].split(separator: ":", maxSplits: 1)
        if parts.count == 2 { roShares.append((String(parts[0]), String(parts[1]))) }
        i += 2
    case "--cpus": guard i + 1 < args.count else { usage() }; cpus = Int(args[i + 1]) ?? 4; i += 2
    case "--ram-gb": guard i + 1 < args.count else { usage() }; ramGB = Int(args[i + 1]) ?? 4; i += 2
    default: usage()
    }
}

let rosettaAvail = VZLinuxRosettaDirectoryShare.availability
fputs("[rosetta-vz] VZLinuxRosettaDirectoryShare availability = \(rosettaAvail.rawValue) (installed=\(rosettaAvail == .installed))\n", stderr)
if checkOnly {
    if disableRosetta {
        print("ROSETTA_VZ_DISABLED")
        exit(0)
    }
    if rosettaAvail == .installed {
        print("ROSETTA_VZ_READY")
        exit(0)
    } else {
        print("ROSETTA_VZ_UNAVAILABLE")
        exit(1)
    }
}

if diskPath == nil && kernelPath == nil { usage() }

let config = VZVirtualMachineConfiguration()
config.cpuCount = max(1, min(cpus, VZVirtualMachineConfiguration.maximumAllowedCPUCount))
config.memorySize = UInt64(max(1, ramGB)) * 1024 * 1024 * 1024

if let k = kernelPath {
    let boot = VZLinuxBootLoader(kernelURL: URL(fileURLWithPath: k))
    if let initrd = initrdPath { boot.initialRamdiskURL = URL(fileURLWithPath: initrd) }
    boot.commandLine = cmdline
    config.bootLoader = boot
} else {
    let efi = VZEFIBootLoader()
    guard let disk = diskPath else { usage() }
    let nvramURL = URL(fileURLWithPath: disk + ".nvram")
    if FileManager.default.fileExists(atPath: nvramURL.path) {
        efi.variableStore = VZEFIVariableStore(url: nvramURL)
    } else {
        efi.variableStore = try VZEFIVariableStore(creatingVariableStoreAt: nvramURL)
    }
    config.bootLoader = efi
}

let platform = VZGenericPlatformConfiguration()
config.platform = platform

if let disk = diskPath {
    let diskAtt = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: disk), readOnly: false)
    config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAtt)]
}

let net = VZVirtioNetworkDeviceConfiguration()
net.attachment = VZNATNetworkDeviceAttachment()
config.networkDevices = [net]

let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
serial.attachment = VZFileHandleSerialPortAttachment(
    fileHandleForReading: FileHandle.standardInput,
    fileHandleForWriting: FileHandle.standardOutput
)
config.serialPorts = [serial]
config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

var fsDevices: [VZDirectorySharingDeviceConfiguration] = []
if !disableRosetta && rosettaAvail == .installed {
    let rosettaShare = try VZLinuxRosettaDirectoryShare()
    let rosettaFS = VZVirtioFileSystemDeviceConfiguration(tag: "rosetta")
    rosettaFS.share = rosettaShare
    fsDevices.append(rosettaFS)
    fputs("[rosetta-vz] Attached virtiofs tag='rosetta' (Apple Linux Rosetta 2)\n", stderr)
} else {
    fputs("[rosetta-vz] Rosetta disabled or unavailable; using guest/third-party x86_64 translator\n", stderr)
}
if let hostDir = sharePath {
    let dirShare = VZSingleDirectoryShare(directory: VZSharedDirectory(url: URL(fileURLWithPath: hostDir), readOnly: false))
    let hostFS = VZVirtioFileSystemDeviceConfiguration(tag: "hostshare")
    hostFS.share = dirShare
    fsDevices.append(hostFS)
    fputs("[rosetta-vz] Attached virtiofs tag='hostshare' -> \(hostDir)\n", stderr)
}
for (tag, dir) in roShares {
    let dirShare = VZSingleDirectoryShare(directory: VZSharedDirectory(url: URL(fileURLWithPath: dir), readOnly: true))
    let fs = VZVirtioFileSystemDeviceConfiguration(tag: tag)
    fs.share = dirShare
    fsDevices.append(fs)
    fputs("[rosetta-vz] Attached virtiofs tag='\(tag)' (ro) -> \(dir)\n", stderr)
}
config.directorySharingDevices = fsDevices

try config.validate()

let vm = VZVirtualMachine(configuration: config, queue: .main)
let delegate = VMDelegate()
vm.delegate = delegate

DispatchQueue.main.async {
    vm.start { result in
        switch result {
        case .success:
            fputs("[rosetta-vz] VM started (cpus=\(config.cpuCount), ram=\(ramGB)GB, rosetta=\(!disableRosetta && rosettaAvail == .installed))\n", stderr)
        case .failure(let err):
            let ns = err as NSError
            fputs("[rosetta-vz] Failed to start VM: \(ns.domain) code=\(ns.code) \(ns.localizedDescription) userInfo=\(ns.userInfo)\n", stderr)
            exit(1)
        }
    }
}

dispatchMain()
