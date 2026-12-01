import Foundation
import IOKit

public struct FanReading: Sendable, Equatable {
    public var rpm: Double
    public var minRPM: Double?
    public var maxRPM: Double?
}

public struct SensorReading: Sendable {
    public var cpuTempAverage: Double?
    public var cpuTempMax: Double?
    public var gpuTempAverage: Double?
    public var gpuTempMax: Double?
    public var systemPower: Double?     // 整机功耗，瓦
    public var fans: [FanReading]
    /// 每个传感器各自的读数（摄氏度）：能效核心、性能核心、GPU。
    /// 性能核心空闲断电时，它的传感器会报一个偏低的固定值（本机实测：一组读数从 52–68 一下全变成 40，
    /// 还出现过把平均拉到 14 的情况），所以“平均”不可靠，界面上的 CPU 温度一律用最热的那个。
    public var efficiencyTemps: [Double] = []
    public var performanceTemps: [Double] = []
    public var gpuTemps: [Double] = []
    public init(cpuTempAverage: Double? = nil, cpuTempMax: Double? = nil, gpuTempAverage: Double? = nil,
                gpuTempMax: Double? = nil, systemPower: Double? = nil, fans: [FanReading] = []) {
        self.cpuTempAverage = cpuTempAverage; self.cpuTempMax = cpuTempMax
        self.gpuTempAverage = gpuTempAverage; self.gpuTempMax = gpuTempMax
        self.systemPower = systemPower; self.fans = fans
    }
}

/// 读 SMC（系统管理控制器：管温度、风扇、供电的小芯片）。苹果芯片上普通用户可读，不需要管理员权限。
///
/// 温度传感器的键名来自 Stats（https://github.com/exelban/stats ，MIT 许可证）的 Modules/Sensors/values.swift，
/// 只用了键名这一事实；读取代码是按 AppleSMC 的调用接口自己写的（原样取自作者自己的项目 perf-kline）。
/// 口径和 Stats 一致：CPU 温度 = 能效核和性能核各传感器的平均；整机功耗 = PSTR（Stats 叫 System Total）。
/// 风扇键 FNum / F0Ac / F0Mn / F0Mx 是 SMC 多年通用的键名（数量 / 实际转速 / 最低 / 最高）。
public final class SMCReader {
    /// 各代芯片的 CPU / GPU 温度键（2026-11-10 取自 Stats master）。
    /// 同一个键在不同代芯片上含义不同，所以按代数选，不取并集；本机读不到的键初始化时剔除。
    static let keyTable: [String: (cpu: [String], gpu: [String])] = [
        "M1": (["Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"],
               ["Tg05", "Tg0D", "Tg0L", "Tg0T"]),
        "M2": (["Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"],
               ["Tg0f", "Tg0j"]),
        "M3": (["Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
                "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"],
               ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"]),
        "M4": (["Te05", "Te0S", "Te09", "Te0H", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"],
               ["Tg0G", "Tg0H", "Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]),
        "M5": (["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K", "Tp0O", "Tp0R", "Tp0U", "Tp0X",
                "Tp0a", "Tp0d", "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"],
               ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"]),
        "M6": (["Tp0j", "Tp0g", "Tp09", "Tp07", "Tp0m", "Tp0L", "Tp0I", "Tp0d", "Tp0E", "Tp0G", "Tp0b", "Tp05",
                "Te07", "Te08", "Te09", "Te0c", "Te0h", "Te0i"],
               ["Tg1e", "Tg0d", "Tg0c", "Tg0b", "Tg1c", "Tg1d", "Tg07", "Tg1f", "Tg09", "Tg0a", "Tg1g", "Tg1h"]),
        "A18": (["Te05", "Te0S", "Tp05", "Tp0D"], ["Tg05", "Tg0D", "Tg0L", "Tg0e"]),
    ]

    /// 从芯片名（如 "Apple M4 Pro"）取出代数（"M4"）；认不出返回 nil。
    public static func generation(fromBrand brand: String) -> String? {
        guard let r = brand.range(of: #"\b(M\d|A18)\b"#, options: .regularExpression) else { return nil }
        return String(brand[r])
    }

    private var conn: io_connect_t = 0
    private var infoCache: [UInt32: KeyInfo] = [:]
    public private(set) var cpuKeys: [String] = []
    public private(set) var gpuKeys: [String] = []
    public private(set) var hasPower = false
    public private(set) var fanCount = 0
    private var fanLimits: [(min: Double?, max: Double?)] = []

    public init() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS else { conn = 0; return }
        let chip = sysctlString("machdep.cpu.brand_string") ?? ""
        if let gen = Self.generation(fromBrand: chip), let keys = Self.keyTable[gen] {
            cpuKeys = keys.cpu.filter { Self.validTemp(readValue($0)) }
            gpuKeys = keys.gpu.filter { Self.validTemp(readValue($0)) }
        }
        hasPower = readValue("PSTR") != nil
        if let n = readValue("FNum"), n >= 1, n <= 8 {
            fanCount = Int(n)
            fanLimits = (0..<fanCount).map { (readValue("F\($0)Mn"), readValue("F\($0)Mx")) }
        }
    }

    deinit { if conn != 0 { IOServiceClose(conn) } }

    static func validTemp(_ v: Double?) -> Bool { if let v { return v > 1 && v < 130 } else { return false } }

    /// 给自检用：每个温度键此刻的原始读数。
    public func rawTemperatures() -> [(key: String, value: Double?)] {
        (cpuKeys + gpuKeys).map { ($0, readValue($0)) }
    }

    public func read() -> SensorReading {
        var r = SensorReading()
        var c: [Double] = []
        for k in cpuKeys {
            guard let v = readValue(k), Self.validTemp(v) else { continue }
            c.append(v)
            if k.hasPrefix("Te") { r.efficiencyTemps.append(v) } else { r.performanceTemps.append(v) }
        }
        if !c.isEmpty { r.cpuTempAverage = c.reduce(0, +) / Double(c.count); r.cpuTempMax = c.max() }
        let g = gpuKeys.compactMap { readValue($0) }.filter { Self.validTemp($0) }
        r.gpuTemps = g
        if !g.isEmpty { r.gpuTempAverage = g.reduce(0, +) / Double(g.count); r.gpuTempMax = g.max() }
        if hasPower, let p = readValue("PSTR"), p >= 0, p < 1000 { r.systemPower = p }
        for i in 0..<fanCount {
            if let rpm = readValue("F\(i)Ac"), rpm >= 0, rpm < 20000 {
                r.fans.append(FanReading(rpm: rpm, minRPM: fanLimits[i].min, maxRPM: fanLimits[i].max))
            }
        }
        return r
    }

    // MARK: AppleSMC 调用接口

    struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        // C 结构体在这里有 3 字节对齐填充；Swift 不会自动补，所以显式写出，保证整体 80 字节。
        var pad: (UInt8, UInt8, UInt8) = (0, 0, 0)
    }

    struct Param {
        var key: UInt32 = 0
        var vers: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var pLimit: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var keyInfo = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
            = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    static let selectorHandleYPCEvent: UInt32 = 2
    static let cmdReadBytes: UInt8 = 5
    static let cmdReadKeyInfo: UInt8 = 9
    static let typeFlt = fourCC("flt ")
    static let typeUI8 = fourCC("ui8 ")
    static let typeUI16 = fourCC("ui16")
    static let typeUI32 = fourCC("ui32")

    static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// 把 SMC 返回的原始字节按类型解成数字。浮点是小端，整数是大端。不认识的类型返回 nil。
    static func decode(type: UInt32, size: UInt32, bytes b: [UInt8]) -> Double? {
        switch (type, size) {
        case (typeFlt, 4):
            return Double(Float(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24))
        case (typeUI8, 1): return Double(b[0])
        case (typeUI16, 2): return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case (typeUI32, 4): return Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        default: return nil
        }
    }

    private func call(_ input: inout Param) -> Bool {
        var output = Param()
        var size = MemoryLayout<Param>.size
        let kr = IOConnectCallStructMethod(conn, Self.selectorHandleYPCEvent, &input, MemoryLayout<Param>.size, &output, &size)
        guard kr == KERN_SUCCESS, output.result == 0 else { return false }
        input = output
        return true
    }

    func readValue(_ key: String) -> Double? {
        guard conn != 0 else { return nil }
        let k = Self.fourCC(key)
        var info = infoCache[k]
        if info == nil {
            var p = Param()
            p.key = k
            p.data8 = Self.cmdReadKeyInfo
            guard call(&p) else { return nil }
            info = p.keyInfo
            infoCache[k] = info
        }
        guard let info, info.dataSize >= 1, info.dataSize <= 4 else { return nil }
        var p = Param()
        p.key = k
        p.keyInfo.dataSize = info.dataSize
        p.data8 = Self.cmdReadBytes
        guard call(&p) else { return nil }
        let b = p.bytes
        return Self.decode(type: info.dataType, size: info.dataSize, bytes: [b.0, b.1, b.2, b.3])
    }
}
