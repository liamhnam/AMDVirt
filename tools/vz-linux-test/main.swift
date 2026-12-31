import Foundation
import Virtualization

// Minimal Virtualization.framework Linux boot + SMP verification runner for AMDVirt.
// Usage: vz-linux-test <vmlinuz> <initramfs> [vcpus] [mem_mb] [timeout_sec]

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: \(args[0]) <vmlinuz> <initramfs> [vcpus=4] [mem_mb=1024] [timeout_sec=45]\n", stderr)
    exit(2)
}

let kernelURL = URL(fileURLWithPath: args[1])
let initrdURL = URL(fileURLWithPath: args[2])
let vcpus = args.count > 3 ? (Int(args[3]) ?? 4) : 4
let memMB = args.count > 4 ? (UInt64(args[4]) ?? 1024) : 1024
let timeoutSec = args.count > 5 ? (Double(args[5]) ?? 45.0) : 45.0

let startTime = Date()

let bootLoader = VZLinuxBootLoader(kernelURL: kernelURL)
bootLoader.initialRamdiskURL = initrdURL
bootLoader.commandLine = "console=hvc0 tsc=reliable rdinit=/test-init"

let config = VZVirtualMachineConfiguration()
config.bootLoader = bootLoader
config.cpuCount = vcpus
config.memorySize = memMB * 1024 * 1024

let inPipe = Pipe()
let outPipe = Pipe()

let serialPort = VZVirtioConsoleDeviceSerialPortConfiguration()
serialPort.attachment = VZFileHandleSerialPortAttachment(
    fileHandleForReading: inPipe.fileHandleForReading,
    fileHandleForWriting: outPipe.fileHandleForWriting
)
config.serialPorts = [serialPort]
config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

do {
    try config.validate()
} catch {
    fputs("ERROR: VZVirtualMachineConfiguration validation failed: \(error)\n", stderr)
    exit(1)
}

let vmQueue = DispatchQueue(label: "com.shaderforge.vz-linux-test")
let vm = VZVirtualMachine(configuration: config, queue: vmQueue)

class VMDelegate: NSObject, VZVirtualMachineDelegate {
    var sawPass = false
    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(startTime))
        print("\n[vz-linux-test] Guest stopped cleanly after \(elapsed)s (sawPass=\(sawPass))")
        exit(sawPass ? 0 : 1)
    }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        fputs("\n[vz-linux-test] Guest stopped with error: \(error)\n", stderr)
        exit(1)
    }
}

let delegate = VMDelegate()
vm.delegate = delegate

let outFH = outPipe.fileHandleForReading
outFH.readabilityHandler = { fh in
    let data = fh.availableData
    if data.isEmpty { return }
    if let text = String(data: data, encoding: .utf8) {
        FileHandle.standardOutput.write(data)
        fflush(stdout)
        if text.contains("VZ_LINUX_TEST_PASS") {
            delegate.sawPass = true
        }
    }
}

DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSec) {
    fputs("\n[vz-linux-test] TIMEOUT after \(Int(timeoutSec))s\n", stderr)
    exit(124)
}

print("[vz-linux-test] Starting \(vcpus)-vCPU \(memMB) MiB Linux VM via Apple Virtualization.framework...")
fflush(stdout)

vmQueue.async {
    vm.start { result in
        switch result {
        case .success:
            let bootStart = String(format: "%.2f", Date().timeIntervalSince(startTime))
            print("[vz-linux-test] vm.start() succeeded in \(bootStart)s")
            fflush(stdout)
        case .failure(let error):
            fputs("[vz-linux-test] vm.start() FAILED: \(error)\n", stderr)
            exit(1)
        }
    }
}

RunLoop.main.run()
