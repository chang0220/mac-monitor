import Foundation
import IOKit
import CIOReport

public struct PowerReading: Sendable {
    public var cpuWatts: Double?
    public var gpuWatts: Double?
    public var aneWatts: Double?            // 神经网络引擎（跑本地 AI 模型的那块）
    /// 核心在干活的那部分时间里的平均频率，MHz。全程空闲时为 nil。
    public var efficiencyMHz: Double?
    public var performanceMHz: Double?
}

public enum PowerMath {
    /// 能量读数换算成焦耳。单位标签是系统给的：mJ / uJ / nJ。不认识的单位返回 nil。
    public static func joules(_ value: Double, unit: String) -> Double? {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "mJ": return value / 1e3
        case "uJ": return value / 1e6
        case "nJ": return value / 1e9
        default: return nil
        }
    }

    /// 解析芯片的频率档位表：每 8 字节一档，前 4 字节是频率（小端）。
    /// 老芯片单位是 Hz、M4 起是 kHz；按数值大小自动分辨，统一成 MHz。值为 0 的档位去掉。
    public static func frequencyTable(_ data: Data) -> [Double] {
        var out: [Double] = []
        var i = 0
        let b = [UInt8](data)
        while i + 8 <= b.count {
            let f = Double(UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24)
            if f > 0 { out.append(f > 1e8 ? f / 1e6 : f / 1e3) }
            i += 8
        }
        return out
    }

    /// 由“每个档位待了多久”算平均频率。states 是（档位名，时长）；
    /// 名字是 IDLE / DOWN / OFF 的是没在干活，不计入；剩下的按顺序对应频率表。
    /// 档位数和频率表对不上时返回 nil（宁可不显示也不显示错的）。
    public static func averageFrequency(states: [(name: String, residency: Double)], table: [Double]) -> (weighted: Double, active: Double)? {
        let active = states.filter { !["IDLE", "DOWN", "OFF"].contains($0.name) }
        guard !table.isEmpty, active.count == table.count else { return nil }
        var sum = 0.0, t = 0.0
        for (i, s) in active.enumerated() { sum += s.residency * table[i]; t += s.residency }
        return (sum, t)
    }
}

/// 读芯片自己记的能耗和各核心频率档位（系统自带的 IOReport 库，powermetrics 命令用的也是这份数据）。
/// 不需要管理员权限。只在同一个线程上调用。
public final class PowerReader {
    private var sub: IOReportSubscriptionRef?
    private var channels: CFMutableDictionary?
    private var prev: CFDictionary?
    private var prevTime: Double?
    private var stateNames: [String: [String]] = [:]
    public let efficiencyTable: [Double]
    public let performanceTable: [Double]

    public init() {
        let t = Self.frequencyTables()
        efficiencyTable = t.e
        performanceTable = t.p
        guard let energy = IOReportCopyChannelsInGroup("Energy Model" as CFString, nil, 0, 0, 0) else { return }
        if let cpu = IOReportCopyChannelsInGroup("CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0) {
            IOReportMergeChannels(energy, cpu, nil)
        }
        // “Energy Model” 组在本机有两百多个通道（每个核心、每个细分部件各一个），只留用得到的三个
        // （实测每次读取从 4.1 毫秒降到 3.0 毫秒；剩下的 3 毫秒是固定开销，和通道数无关，
        // 所以调用方把读取间隔拉长到几秒一次、窗口不可见时干脆不读）。
        if let all = (energy as NSDictionary)["IOReportChannels"] as? [NSDictionary] {
            let keep = all.filter { ch in
                let d = ch as CFDictionary
                if (IOReportChannelGetGroup(d) as String?) != "Energy Model" { return true }
                let name = IOReportChannelGetChannelName(d) as String? ?? ""
                return name == "CPU Energy" || name == "GPU Energy" || name.hasPrefix("ANE")
            }
            (energy as NSMutableDictionary)["IOReportChannels"] = keep
        }
        var subscribed: Unmanaged<CFMutableDictionary>?
        sub = IOReportCreateSubscription(nil, energy, &subscribed, 0, nil)
        channels = subscribed?.takeRetainedValue()
    }

    /// 能效核、性能核的频率档位表（MHz）。来自设备树 pmgr 节点的 voltage-states1-sram / voltage-states5-sram
    /// （macmon 等开源工具用的同一处数据）。
    static func frequencyTables() -> (e: [Double], p: [Double]) {
        func table(_ entry: io_registry_entry_t, _ key: String) -> [Double] {
            (IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue() as? Data).map(PowerMath.frequencyTable) ?? []
        }
        let direct = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        if direct != 0 {
            defer { IOObjectRelease(direct) }
            let r = (table(direct, "voltage-states1-sram"), table(direct, "voltage-states5-sram"))
            if !r.0.isEmpty || !r.1.isEmpty { return r }
        }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &it) == KERN_SUCCESS else { return ([], []) }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let r = (table(s, "voltage-states1-sram"), table(s, "voltage-states5-sram"))
            if !r.0.isEmpty || !r.1.isEmpty { return r }
        }
        return ([], [])
    }

    /// 给自检用：列出订阅到的全部通道（组 / 子组 / 名字 / 单位）。
    public func channelList() -> [String] {
        guard let sub, let channels, let s = IOReportCreateSamples(sub, channels, nil) else { return [] }
        let items = ((s as NSDictionary)["IOReportChannels"] as? [NSDictionary]) ?? []
        return items.map { ch in
            let d = ch as CFDictionary
            return "\(IOReportChannelGetGroup(d) as String? ?? "") / \(IOReportChannelGetSubGroup(d) as String? ?? "") / \(IOReportChannelGetChannelName(d) as String? ?? "") [\(IOReportChannelGetUnitLabel(d) as String? ?? "")]"
        }
    }

    /// 给自检用：隔 seconds 秒采两次，列出能耗通道这段时间的原始增量（只列不为 0 的）。
    public func energyDeltas(seconds: Double) -> [String] {
        guard let sub, let channels, let a = IOReportCreateSamples(sub, channels, nil) else { return [] }
        Thread.sleep(forTimeInterval: seconds)
        guard let b = IOReportCreateSamples(sub, channels, nil), let delta = IOReportCreateSamplesDelta(a, b, nil) else { return [] }
        let items = ((delta as NSDictionary)["IOReportChannels"] as? [NSDictionary]) ?? []
        return items.compactMap { ch in
            let d = ch as CFDictionary
            guard (IOReportChannelGetGroup(d) as String?) == "Energy Model" else { return nil }
            let v = IOReportSimpleGetIntegerValue(d, 0)
            return v == 0 ? nil : "\(IOReportChannelGetChannelName(d) as String? ?? "") = \(v) \(IOReportChannelGetUnitLabel(d) as String? ?? "")"
        }
    }

    /// 忘掉上一次的基准（停读一阵之后再读时用，免得把停读期间也算进平均）。
    public func reset() { prev = nil; prevTime = nil }

    /// 第一次调用只记基准，返回 nil。返回的是上一次调用到这一次之间的平均值。
    public func read(now: Double) -> PowerReading? {
        guard let sub, let channels, let cur = IOReportCreateSamples(sub, channels, nil) else { return nil }
        defer { prev = cur; prevTime = now }
        guard let prev, let pt = prevTime, now > pt,
              let delta = IOReportCreateSamplesDelta(prev, cur, nil) else { return nil }
        let dt = now - pt
        let items = ((delta as NSDictionary)["IOReportChannels"] as? [NSDictionary]) ?? []
        var r = PowerReading()
        var eSum = 0.0, eT = 0.0, pSum = 0.0, pT = 0.0
        var eOK = false, pOK = false
        for ch in items {
            let d = ch as CFDictionary
            let group = IOReportChannelGetGroup(d) as String? ?? ""
            let name = IOReportChannelGetChannelName(d) as String? ?? ""
            if group == "Energy Model" {
                guard let j = PowerMath.joules(Double(IOReportSimpleGetIntegerValue(d, 0)),
                                               unit: IOReportChannelGetUnitLabel(d) as String? ?? "") else { continue }
                let w = j / dt
                // 通道名在本机用 --channels 核对过：整颗 CPU 是 "CPU Energy"，GPU 是 "GPU Energy"，神经网络引擎以 "ANE" 开头。
                if name == "CPU Energy" { r.cpuWatts = (r.cpuWatts ?? 0) + w }
                else if name == "GPU Energy" { r.gpuWatts = (r.gpuWatts ?? 0) + w }
                else if name.hasPrefix("ANE") { r.aneWatts = (r.aneWatts ?? 0) + w }
            } else if group == "CPU Stats" {
                let isE = name.hasPrefix("ECPU"), isP = name.hasPrefix("PCPU")
                guard isE || isP else { continue }
                let n = IOReportStateGetCount(d)
                // 档位名字不会变，每个通道只取一次（取名字要把系统字符串转一遍，比读数字慢得多）。
                var names = stateNames[name]
                if names == nil || names!.count != Int(n) {
                    names = (0..<n).map { IOReportStateGetNameForIndex(d, $0) as String? ?? "" }
                    stateNames[name] = names
                }
                var states: [(name: String, residency: Double)] = []
                states.reserveCapacity(Int(n))
                for i in 0..<n { states.append((names![Int(i)], Double(IOReportStateGetResidency(d, i)))) }
                guard let a = PowerMath.averageFrequency(states: states, table: isE ? efficiencyTable : performanceTable) else { continue }
                if isE { eSum += a.weighted; eT += a.active; eOK = true }
                else { pSum += a.weighted; pT += a.active; pOK = true }
            }
        }
        // 系统在跑，CPU 不可能一点电都不耗；读到正好 0 说明这个系统版本没给数
        // （macOS 27.2 测试版上 CPU 的全部能耗通道都是 0，macmon 同样读到 0），按“读不到”处理，不显示成 0 瓦。
        if r.cpuWatts == 0 { r.cpuWatts = nil; if r.aneWatts == 0 { r.aneWatts = nil } }
        if eOK, eT > 0 { r.efficiencyMHz = eSum / eT }
        if pOK, pT > 0 { r.performanceMHz = pSum / pT }
        return r
    }
}

public enum GPUMath {
    /// 由“每个档位待了多久”算显卡在干活的时间占比（0–100）。
    /// 名字是 IDLE / OFF / DOWN 的档位是没在干活。总时长为 0 时返回 nil。
    public static func activePercent(states: [(name: String, residency: Double)]) -> Double? {
        var active = 0.0, total = 0.0
        for s in states {
            total += s.residency
            if !["IDLE", "OFF", "DOWN"].contains(s.name) { active += s.residency }
        }
        return total > 0 ? active / total * 100 : nil
    }
}

/// 显卡利用率：两次读取之间，显卡有百分之多少的时间在干活。
///
/// 为什么不用图形驱动公布的 “Device Utilization %”：那是驱动自己隔一阵更新一次的瞬时值。
/// 本机 2026-11-30 实测，每 0.2 秒读一次得到 0 0 14 0 0 16 0 0 13 …（在 0 和十几之间跳），
/// 同一时间按时长统计的占比稳定在 21% 左右。按秒去读那个瞬时值，画出来的曲线就是一排小尖角，不代表真实负载。
///
/// 这里读的是 IOReport 的 “GPU Stats / GPU Performance States” 里 GPUPH 通道（各频率档位的累计停留时长），
/// 两次相减再算占比，是这段时间的精确平均，不是抽样。做法和开源工具 macmon（MIT 许可证）的 gpu active ratio 相同，
/// 代码是自己写的。只在同一个线程上调用。
public final class GPUActivityReader {
    private var sub: IOReportSubscriptionRef?
    private var channels: CFMutableDictionary?
    private var prev: CFDictionary?
    private var names: [String] = []

    public init() {
        guard let ch = IOReportCopyChannelsInGroup("GPU Stats" as CFString, "GPU Performance States" as CFString, 0, 0, 0) else { return }
        if let all = (ch as NSDictionary)["IOReportChannels"] as? [NSDictionary] {
            (ch as NSMutableDictionary)["IOReportChannels"] = all.filter { (IOReportChannelGetChannelName($0 as CFDictionary) as String?) == "GPUPH" }
        }
        var subscribed: Unmanaged<CFMutableDictionary>?
        sub = IOReportCreateSubscription(nil, ch, &subscribed, 0, nil)
        channels = subscribed?.takeRetainedValue()
    }

    /// 这台机器上有没有这份数据（没有时调用方退回用驱动公布的瞬时值）。
    public var available: Bool { sub != nil && channels != nil }

    public func reset() { prev = nil }

    /// 第一次调用只记基准，返回 nil。
    public func read() -> Double? {
        guard let sub, let channels, let cur = IOReportCreateSamples(sub, channels, nil) else { return nil }
        defer { prev = cur }
        guard let prev, let delta = IOReportCreateSamplesDelta(prev, cur, nil),
              let ch = ((delta as NSDictionary)["IOReportChannels"] as? [NSDictionary])?.first else { return nil }
        let d = ch as CFDictionary
        let n = IOReportStateGetCount(d)
        if names.count != Int(n) { names = (0..<n).map { IOReportStateGetNameForIndex(d, $0) as String? ?? "" } }
        return GPUMath.activePercent(states: (0..<n).map { (names[Int($0)], Double(IOReportStateGetResidency(d, $0))) })
    }
}
