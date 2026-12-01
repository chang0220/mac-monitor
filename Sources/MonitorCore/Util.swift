import Foundation
import Darwin

func sysctlInt(_ name: String) -> Int64? {
    var v: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
    if size == 4 { return Int64(Int32(truncatingIfNeeded: v)) }
    return v
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
    return String(cString: buf)
}

/// 固定长度的历史记录：满了以后丢掉最旧的。
public struct Ring {
    public let capacity: Int
    public private(set) var values: [Double] = []

    public init(capacity: Int) {
        self.capacity = Swift.max(1, capacity)
        values.reserveCapacity(self.capacity)
    }

    public mutating func push(_ v: Double) {
        if values.count >= capacity { values.removeFirst(values.count - capacity + 1) }
        values.append(v)
    }

    public var last: Double? { values.last }
    public var max: Double { values.max() ?? 0 }
}

/// 数字转成给人看的文字。
public enum Fmt {
    /// 字节数。binary = true 按 1024 进位（内存，和“活动监视器”一致）；false 按 1000 进位（磁盘、网络，和“访达”一致）。
    public static func bytes(_ v: Double, binary: Bool = false) -> String {
        let k = binary ? 1024.0 : 1000.0
        let units = ["B", "KB", "MB", "GB", "TB"]
        var x = Swift.max(0, v)
        var i = 0
        while x >= k && i < units.count - 1 { x /= k; i += 1 }
        if i == 0 { return "\(Int(x)) B" }
        return String(format: x >= 100 ? "%.0f %@" : (x >= 10 ? "%.1f %@" : "%.2f %@"), x, units[i])
    }

    /// 每秒字节数。
    public static func rate(_ v: Double) -> String { bytes(v) + "/s" }

    public static func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }

    /// 时长：不足 1 小时显示“x 分”，不足 1 天显示“x 小时 y 分”，否则“x 天 y 小时”。
    public static func duration(_ seconds: Double) -> String {
        let s = Int(Swift.max(0, seconds))
        let d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
        if d > 0 { return "\(d) 天 \(h) 小时" }
        if h > 0 { return "\(h) 小时 \(m) 分" }
        return "\(m) 分"
    }

    /// 运行时间，任务管理器的写法：天:时:分:秒。
    public static func clock(_ seconds: Double) -> String {
        let s = Int(Swift.max(0, seconds))
        return String(format: "%d:%02d:%02d:%02d", s / 86400, s % 86400 / 3600, s % 3600 / 60, s % 60)
    }

    /// 频率（输入 MHz）。
    public static func frequency(_ mhz: Double) -> String { String(format: "%.2f GHz", mhz / 1000) }

    /// 图表纵轴上限：取不小于 v 的 1 / 2 / 5 ×10ⁿ。
    public static func niceCeiling(_ v: Double, floor: Double) -> Double {
        let x = Swift.max(v, floor)
        let p = pow(10, Foundation.floor(log10(x)))
        for m in [1.0, 2.0, 5.0, 10.0] where m * p >= x { return m * p }
        return 10 * p
    }
}
