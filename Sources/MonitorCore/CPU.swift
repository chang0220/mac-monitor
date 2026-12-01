import Foundation
import Darwin
import IOKit

public enum CoreKind: Sendable { case efficiency, performance }

public struct CoreUsage: Equatable, Sendable {
    public var user: Double     // 0–100
    public var system: Double   // 0–100
    public var busy: Double { user + system }
    public init(user: Double, system: Double) { self.user = user; self.system = system }
}

public struct CPUReading: Sendable {
    /// 全部核心合计（三项相加 = 100）。
    public var user: Double
    public var system: Double
    public var idle: Double
    public var cores: [CoreUsage]
    public var busy: Double { user + system }
}

public enum CPUMath {
    /// 由一个核心前后两次的累计时钟滴答算出占用。数组顺序是系统定义的 [user, system, idle, nice]。
    /// nice（低优先级的用户程序）并入 user，和“活动监视器”口径一致。计数器是 32 位，用回绕减法处理溢出。
    public static func usage(prev: [UInt32], cur: [UInt32]) -> (usage: CoreUsage, busyTicks: Double, userTicks: Double, sysTicks: Double, totalTicks: Double) {
        let d = (0..<4).map { Double(cur[$0] &- prev[$0]) }
        let user = d[0] + d[3], sys = d[1], total = user + sys + d[2]
        guard total > 0 else { return (CoreUsage(user: 0, system: 0), 0, 0, 0, 0) }
        return (CoreUsage(user: user / total * 100, system: sys / total * 100), user + sys, user, sys, total)
    }
}

public final class CPUReader {
    private var last: [[UInt32]] = []

    public init() {}

    /// 每个逻辑核心是能效核还是性能核。读设备树里 cpu 节点的 cluster-type（E / P）；
    /// 读不到时按 sysctl 的能效核数量，把编号靠前的当能效核。
    public static func coreKinds() -> [CoreKind] {
        let n = Int(sysctlInt("hw.ncpu") ?? 0)
        var kinds = [CoreKind?](repeating: nil, count: n)
        var it: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPlatformDevice"), &it) == KERN_SUCCESS {
            while case let s = IOIteratorNext(it), s != 0 {
                defer { IOObjectRelease(s) }
                guard let ct = IORegistryEntryCreateCFProperty(s, "cluster-type" as CFString, nil, 0)?.takeRetainedValue() as? Data,
                      let idData = IORegistryEntryCreateCFProperty(s, "logical-cpu-id" as CFString, nil, 0)?.takeRetainedValue()
                else { continue }
                var id = -1
                if let num = idData as? NSNumber { id = num.intValue }
                else if let d = idData as? Data, d.count >= 4 { id = Int(d.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
                guard id >= 0, id < n else { continue }
                kinds[id] = ct.first == UInt8(ascii: "E") ? .efficiency : .performance
            }
            IOObjectRelease(it)
        }
        if kinds.allSatisfy({ $0 != nil }) { return kinds.map { $0! } }
        let e = Int(sysctlInt("hw.perflevel1.logicalcpu") ?? 0)
        return (0..<n).map { $0 < e ? .efficiency : .performance }
    }

    /// 第一次调用只记基准，返回 nil。
    public func read() -> CPUReading? {
        var n: natural_t = 0
        var info: processor_info_array_t?
        var cnt: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &cnt) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(cnt) * MemoryLayout<integer_t>.stride)) }
        let cores = Int(n)
        var ticks: [[UInt32]] = []
        ticks.reserveCapacity(cores)
        for c in 0..<cores {
            let base = c * Int(CPU_STATE_MAX)
            ticks.append((0..<Int(CPU_STATE_MAX)).map { UInt32(bitPattern: info[base + $0]) })
        }
        defer { last = ticks }
        guard last.count == cores else { return nil }

        var per: [CoreUsage] = []
        var u = 0.0, s = 0.0, t = 0.0
        for c in 0..<cores {
            let r = CPUMath.usage(prev: last[c], cur: ticks[c])
            per.append(r.usage)
            u += r.userTicks; s += r.sysTicks; t += r.totalTicks
        }
        guard t > 0 else { return nil }
        return CPUReading(user: u / t * 100, system: s / t * 100, idle: (t - u - s) / t * 100, cores: per)
    }
}

public enum SystemReader {
    /// 当前进程总数（包括其他用户的进程）。
    public static func processCount() -> Int? {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return got > 0 ? Int(got) : nil
    }

    /// 1 / 5 / 15 分钟平均负载（和 uptime 命令相同）。
    public static func loadAverage() -> [Double] {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? l : []
    }

    /// 开机到现在的秒数。
    public static func uptime() -> Double? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date().timeIntervalSince1970 - Double(tv.tv_sec)
    }
}

/// 不会变的机器信息，启动时读一次。
public struct MachineInfo: Sendable {
    public var model: String        // 例如 "MacBook Pro"，读不到时是型号代码 "Mac16,8"
    public var modelCode: String
    public var chip: String
    public var performanceCores: Int
    public var efficiencyCores: Int
    public var memoryBytes: Double
    public var osVersion: String

    public static func read() -> MachineInfo {
        let code = sysctlString("hw.model") ?? ""
        var name = code
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if entry != 0 {
            if let d = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data,
               let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")), !s.isEmpty {
                name = s
            }
            IOObjectRelease(entry)
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return MachineInfo(model: name, modelCode: code,
                           chip: sysctlString("machdep.cpu.brand_string") ?? "",
                           performanceCores: Int(sysctlInt("hw.perflevel0.physicalcpu") ?? 0),
                           efficiencyCores: Int(sysctlInt("hw.perflevel1.physicalcpu") ?? 0),
                           memoryBytes: Double(sysctlInt("hw.memsize") ?? 0),
                           osVersion: "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""))
    }
}
