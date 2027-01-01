import Foundation
import IOKit

// How to read these follows Stats (https://github.com/exelban/stats, MIT, see LICENSE-Stats).

func uptimeSeconds() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }   // stops during sleep

// MARK: - Temperatures (SMC)

/// CPU and GPU temperature keys per chip, from Stats 3.1.0. Add new chips from there.
private let temperatureKeys: [(chip: String, cpu: [String], gpu: [String])] = [
    ("Apple M5",
     ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K", "Tp0O", "Tp0R", "Tp0U", "Tp0X",
      "Tp0a", "Tp0d", "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"],
     ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"]),
    ("Apple M4",
     ["Te05", "Te0S", "Te09", "Te0H", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"],
     ["Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]),
]

private struct SMCParam {
    struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
    struct Limit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    struct Info { var size: UInt32 = 0, type: UInt32 = 0, attributes: UInt8 = 0 }
    var key: UInt32 = 0
    var version = Version()
    var limit = Limit()
    var info = Info()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var command: UInt8 = 0
    var index: UInt32 = 0
    var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
}

private func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

final class SMC {
    private var connection: io_connect_t = 0
    private let cpuKeys: [UInt32]
    private let gpuKeys: [UInt32]
    private var lastGPU: (value: Double, time: Double)?

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        if service != 0 {
            IOServiceOpen(service, mach_task_self_, 0, &connection)
            IOObjectRelease(service)
        }
        let conn = connection
        // Keep the keys this Mac has as floats. Checked once, so each later read takes a single call.
        func available(_ keys: [String]) -> [UInt32] {
            keys.map(fourCC).filter { key in
                var input = SMCParam()
                input.key = key
                input.command = 9   // read key info
                guard let out = SMC.call(conn, &input) else { return false }
                return out.info.type == fourCC("flt ") && out.info.size == 4
            }
        }
        let chip = sysctlString("machdep.cpu.brand_string")
        let keys = temperatureKeys.first { chip.hasPrefix($0.chip) }
        cpuKeys = available(keys?.cpu ?? [])
        gpuKeys = available(keys?.gpu ?? [])
    }

    private static func call(_ conn: io_connect_t, _ input: inout SMCParam) -> SMCParam? {
        var output = SMCParam()
        var size = MemoryLayout<SMCParam>.stride
        let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCParam>.stride, &output, &size)
        return r == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    private func read(_ key: UInt32) -> Double? {
        var input = SMCParam()
        input.key = key
        input.info.size = 4
        input.command = 5   // read value
        guard let out = Self.call(connection, &input) else { return nil }
        return Double(Float(bitPattern: UInt32(truncatingIfNeeded: out.bytes.0)))
    }

    var cpuTemperature: Double? { hottest(cpuKeys.compactMap(read)) }

    /// An idle GPU switches off for seconds at a time and then has no reading at all. Keep the last one for a minute,
    /// but not longer: an old high value must not count toward the heat rule.
    var gpuTemperature: Double? {
        let now = uptimeSeconds()
        if let value = hottest(gpuKeys.compactMap(read)) { lastGPU = (value, now) }
        return lastGPU.flatMap { now - $0.time < 60 ? $0.value : nil }
    }

    var keyCounts: String { "cpu \(cpuKeys.count), gpu \(gpuKeys.count)" }
}

func sysctlString(_ name: String) -> String {
    var size = 0
    sysctlbyname(name, nil, &size, nil, 0)
    guard size > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: size)
    sysctlbyname(name, &buffer, &size, nil, 0)
    return String(cString: buffer)
}

// MARK: - CPU

/// Total CPU usage since the previous read; nil on the first read
final class CPUReader {
    private let host = mach_host_self()
    private var hasBaseline = false
    private var ticks = host_cpu_load_info()

    func read() -> Double? {
        let before = ticks
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &ticks) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        defer { hasBaseline = true }
        guard hasBaseline else { return nil }
        // The counters are 32-bit and wrap around, hence &-
        let a = ticks.cpu_ticks, b = before.cpu_ticks
        let idle = Double(a.2 &- b.2)
        let busy = Double(a.0 &- b.0) + Double(a.1 &- b.1) + Double(a.3 &- b.3)
        return idle + busy > 0 ? busy / (idle + busy) * 100 : nil
    }
}

/// CPU time of every process. Only ps can see processes of other users such as root, so this runs ps, as Stats does.
func readProcesses() -> [Int32: ProcSample] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-Aceo", "pid=,etime=,time=,comm="]
    task.environment = ["LANG": "en_US.UTF-8"]   // without it, non-ASCII process names come out garbled
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return [:] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return parsePS(String(decoding: data, as: UTF8.self))
}

// MARK: - GPU

final class GPUReader {
    private let accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))

    func read() -> Double? {
        // Fetch this one property; IORegistryEntryCreateCFProperties would copy them all
        guard let stats = property(accelerator, "PerformanceStatistics") as? [String: Any],
              let value = stats["Device Utilization %"] as? NSNumber else { return nil }
        return min(100, value.doubleValue)
    }

    /// GPU time used so far by each GPU client
    func clients() -> [UInt64: GPUClient] {
        var result: [UInt64: GPUClient] = [:]
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == kIOReturnSuccess else { return [:] }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(child, &id) == kIOReturnSuccess,
                  let queues = property(child, "AppUsage") as? [[String: Any]], !queues.isEmpty,
                  let creator = property(child, "IOUserClientCreator") as? String,   // "pid 397, WindowServer"
                  let pid = creator.dropFirst(4).split(separator: ",").first.flatMap({ Int32($0) }) else { continue }
            let ns = queues.reduce(UInt64(0)) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
            result[id] = GPUClient(pid: pid, nanoseconds: ns)
        }
        return result
    }

    private func property(_ entry: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
