import Foundation
import Darwin
import IOKit

public struct MemoryReading: Sendable {
    public var total: Double        // 以下都是字节
    public var app: Double          // App 内存
    public var wired: Double        // 联动内存（系统锁住、不能换出的）
    public var compressed: Double   // 被压缩的内存
    public var cached: Double       // 缓存文件（随时可以让出来）
    public var free: Double
    public var swapUsed: Double
    public var swapTotal: Double
    /// 系统自己给的内存压力等级：1 正常、2 警告、4 严重。读不到是 0。
    public var pressureLevel: Int
    /// 两次采样之间换出 / 换入交换区的速度（字节 / 秒）。第一次没有。
    public var swapOutRate: Double?
    public var swapInRate: Double?

    /// 已使用 = App + 联动 + 压缩，和“活动监视器”的“已使用内存”同口径。
    public var used: Double { app + wired + compressed }
    public var usedPercent: Double { total > 0 ? used / total * 100 : 0 }
}

public enum MemoryMath {
    /// 由内核的页数统计算出各部分字节数。
    /// App 内存 = internal − purgeable，缓存文件 = external + purgeable（Stats 的算法，结果和“活动监视器”一致）。
    public static func breakdown(pageSize: Double, total: Double, internalPages: Double, purgeable: Double,
                                 wired: Double, compressor: Double, external: Double)
        -> (app: Double, wired: Double, compressed: Double, cached: Double, free: Double) {
        let app = max(0, internalPages - purgeable) * pageSize
        let w = wired * pageSize
        let c = compressor * pageSize
        let cached = (external + purgeable) * pageSize
        return (app, w, c, cached, max(0, total - app - w - c - cached))
    }
}

public final class MemoryReader {
    private let totalBytes = Double(sysctlInt("hw.memsize") ?? 0)
    private var lastSwap: (ins: UInt64, outs: UInt64)?

    public init() {}

    public func read(dt: Double?) -> MemoryReading? {
        var vm = vm_statistics64()
        var c = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &c) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = Double(vm_kernel_page_size)
        let b = MemoryMath.breakdown(pageSize: page, total: totalBytes,
                                     internalPages: Double(vm.internal_page_count), purgeable: Double(vm.purgeable_count),
                                     wired: Double(vm.wire_count), compressor: Double(vm.compressor_page_count),
                                     external: Double(vm.external_page_count))
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0

        var outRate: Double?, inRate: Double?
        if let l = lastSwap, let dt, dt > 0 {
            outRate = vm.swapouts >= l.outs ? Double(vm.swapouts - l.outs) * page / dt : 0
            inRate = vm.swapins >= l.ins ? Double(vm.swapins - l.ins) * page / dt : 0
        }
        lastSwap = (vm.swapins, vm.swapouts)

        return MemoryReading(total: totalBytes, app: b.app, wired: b.wired, compressed: b.compressed,
                             cached: b.cached, free: b.free,
                             swapUsed: hasSwap ? Double(swap.xsu_used) : 0,
                             swapTotal: hasSwap ? Double(swap.xsu_total) : 0,
                             pressureLevel: Int(sysctlInt("kern.memorystatus_vm_pressure_level") ?? 0),
                             swapOutRate: outRate, swapInRate: inRate)
    }
}

// MARK: - GPU

public struct GPUReading: Sendable {
    public var name: String
    public var utilization: Double          // 0–100
    public var memoryInUse: Double?         // 字节（苹果芯片上显存和内存是同一块，这是 GPU 正在用的部分）
    public var memoryAllocated: Double?
}

public enum GPUReader {
    /// 读图形驱动公布的 PerformanceStatistics。多块 GPU 时取占用最高的那块。
    public static func read() -> GPUReading? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: GPUReading?
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let d = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
                  let u = (d["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            if let b = best, b.utilization >= u { continue }
            var name = ""
            if let m = IORegistryEntryCreateCFProperty(s, "model" as CFString, nil, 0)?.takeRetainedValue() {
                if let str = m as? String { name = str }
                else if let data = m as? Data { name = String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? "" }
            }
            best = GPUReading(name: name, utilization: min(100, max(0, u)),
                              memoryInUse: (d["In use system memory"] as? NSNumber)?.doubleValue,
                              memoryAllocated: (d["Alloc system memory"] as? NSNumber)?.doubleValue)
        }
        return best
    }
}
