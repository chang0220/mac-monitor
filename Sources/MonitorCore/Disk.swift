import Foundation
import IOKit

public struct DiskIOReading: Sendable {
    public var readRate: Double     // 字节 / 秒
    public var writeRate: Double
    public var totalRead: Double    // 开机以来累计字节
    public var totalWritten: Double
}

public struct VolumeInfo: Sendable, Equatable {
    public var name: String
    public var total: Double
    /// 可用空间。系统盘用“访达”的口径（把可清除的缓存也算作可用）。
    public var available: Double
    public var isInternal: Bool
    public var used: Double { max(0, total - available) }
}

public final class DiskReader {
    private var last: (r: Double, w: Double)?

    public init() {}

    /// 累加所有存储驱动的统计（和 iostat 命令是同一个数据源）。
    public func read(dt: Double?) -> DiskIOReading? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var br = 0.0, bw = 0.0
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let d = IORegistryEntryCreateCFProperty(s, "Statistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            br += (d["Bytes (Read)"] as? NSNumber)?.doubleValue ?? 0
            bw += (d["Bytes (Write)"] as? NSNumber)?.doubleValue ?? 0
        }
        defer { last = (br, bw) }
        var rr = 0.0, wr = 0.0
        // 磁盘被推出时累计值会变小，这时记 0。
        if let l = last, let dt, dt > 0 {
            rr = max(0, br - l.r) / dt
            wr = max(0, bw - l.w) / dt
        }
        return DiskIOReading(readRate: rr, writeRate: wr, totalRead: br, totalWritten: bw)
    }

    /// 已挂载的卷（系统隐藏的卷不列）。
    public static func volumes() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { continue }
            var avail = Double(v.volumeAvailableCapacity ?? 0)
            if let imp = v.volumeAvailableCapacityForImportantUsage, imp > 0 { avail = Double(imp) }
            out.append(VolumeInfo(name: v.volumeName ?? u.lastPathComponent, total: Double(total),
                                  available: avail, isInternal: v.volumeIsInternal ?? false))
        }
        return out
    }
}

// MARK: - 电池

public struct BatteryReading: Sendable {
    public var percent: Double
    public var isCharging: Bool
    public var externalConnected: Bool
    public var fullyCharged: Bool
    public var cycleCount: Int?
    public var designCycleCount: Int?
    /// 电池现在充满能装多少（毫安时）和出厂设计值；比值就是剩余容量比例（原始读数，系统设置里显示的是经过平滑的数）。
    public var rawMaxCapacity: Double?
    public var designCapacity: Double?
    public var temperature: Double?     // 摄氏度
    public var voltage: Double?         // 伏
    public var amperage: Double?        // 安；正数是在充电，负数是在放电
    public var timeRemainingMinutes: Int?
    public var adapterWatts: Double?
    public var adapterName: String?

    /// 流进（正）或流出（负）电池的功率，瓦。
    public var batteryPower: Double? {
        guard let v = voltage, let a = amperage else { return nil }
        return v * a
    }
    public var healthPercent: Double? {
        guard let m = rawMaxCapacity, let d = designCapacity, d > 0 else { return nil }
        return m / d * 100
    }
}

public enum BatteryReader {
    /// 没有电池的机器（台式机）返回 nil。
    public static func read() -> BatteryReading? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any] else { return nil }
        // 新系统把容量放进了 BatteryData 子表，两处都找。
        let sub = d["BatteryData"] as? [String: Any]
        func num(_ k: String) -> Double? { ((d[k] ?? sub?[k]) as? NSNumber)?.doubleValue }
        func signed(_ k: String) -> Double? { (d[k] as? NSNumber).map { Double($0.int64Value) } }
        guard let pct = num("CurrentCapacity") else { return nil }
        let adapter = d["AdapterDetails"] as? [String: Any]
        var remaining: Int?
        if let t = num("TimeRemaining"), t > 0, t < 6000 { remaining = Int(t) }
        return BatteryReading(
            percent: pct,
            isCharging: (d["IsCharging"] as? Bool) ?? false,
            externalConnected: (d["ExternalConnected"] as? Bool) ?? false,
            fullyCharged: (d["FullyCharged"] as? Bool) ?? false,
            cycleCount: num("CycleCount").map { Int($0) },
            designCycleCount: num("DesignCycleCount9C").map { Int($0) },
            rawMaxCapacity: num("AppleRawMaxCapacity"),
            designCapacity: num("DesignCapacity"),
            temperature: num("Temperature").map { $0 / 100 },
            voltage: num("Voltage").map { $0 / 1000 },
            amperage: signed("Amperage").map { $0 / 1000 },
            timeRemainingMinutes: remaining,
            adapterWatts: (adapter?["Watts"] as? NSNumber)?.doubleValue,
            adapterName: adapter?["Name"] as? String)
    }
}
