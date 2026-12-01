import Foundation

/// 一次采样拿到的全部读数。读不到的项是 nil 或空，界面上对应位置显示“—”。
public struct Snapshot: Sendable {
    public var time: Double
    public var cpu: CPUReading?
    public var load: [Double] = []
    public var processCount: Int?
    public var uptime: Double?
    public var memory: MemoryReading?
    public var gpu: GPUReading?
    public var net: NetReading?
    public var disk: DiskIOReading?
    public var volumes: [VolumeInfo] = []
    public var battery: BatteryReading?
    public var wifi: WiFiReading?
    public var sensors = SensorReading()
    public var power: PowerReading?
    public var processes: ProcessSnapshot?
}

/// 把所有读取器组合起来。只能在同一个线程（串行队列）上调用。
public final class SystemSampler {
    public let machine = MachineInfo.read()
    public let coreKinds = CPUReader.coreKinds()
    private let cpu = CPUReader()
    private let mem = MemoryReader()
    private let net = NetworkReader()
    private let disk = DiskReader()
    private let smc = SMCReader()
    private let power = PowerReader()
    private let procs = ProcessSampler()
    private var lastTime: Double?
    private var lastHeavyTime = 0.0
    private var lastProcTime = 0.0
    private var hadDetail = false
    private var lastPower: PowerReading?
    private var lastSlowTime = 0.0
    private var volumes: [VolumeInfo] = []
    private var battery: BatteryReading?
    private var wifi: WiFiReading?
    private var lastProcesses: ProcessSnapshot?

    /// 功耗频率（每读一次固定约 3 毫秒）两次之间的最短间隔（秒）。
    public static let heavyInterval = 4.0
    /// 进程列表两次之间的最短间隔（秒）。
    public static let processInterval = 2.0
    /// 电池、磁盘容量这类变化慢的读数的刷新间隔（秒）。
    public static let slowInterval = 10.0

    private let gpuActivity = GPUActivityReader()

    public init() {}

    public var powerChannels: [String] { power.channelList() }
    public func energyDeltas(seconds: Double) -> [String] { power.energyDeltas(seconds: seconds) }
    public var frequencyTables: (e: [Double], p: [Double]) { (power.efficiencyTable, power.performanceTable) }
    public var temperatureKeys: (cpu: [String], gpu: [String]) { (smc.cpuKeys, smc.gpuKeys) }

    /// 采一次。
    /// detail = false（窗口没人看）时只读便宜的几项：处理器、内存、网络、磁盘读写；
    /// 图形处理器、温度风扇、功耗频率、进程列表、电池、磁盘容量都不读。
    /// detail = true 时读全部传感器；功耗频率间隔不短于 4 秒。processes = true 时另外读进程列表。
    public func sample(now: Double = Date().timeIntervalSince1970, detail: Bool, processes: Bool = false) -> Snapshot {
        let dt = lastTime.flatMap { now > $0 ? now - $0 : nil }
        lastTime = now
        var s = Snapshot(time: now)
        s.cpu = cpu.read()
        s.memory = mem.read(dt: dt)
        s.net = net.read(dt: dt)
        s.disk = disk.read(dt: dt)

        guard detail else {
            if hadDetail {
                hadDetail = false
                procs.reset(); power.reset(); gpuActivity.reset()
                lastProcesses = nil; lastPower = nil
                lastHeavyTime = 0; lastSlowTime = 0; lastProcTime = 0
            }
            return s
        }
        hadDetail = true
        // 显卡：名字和显存来自图形驱动；利用率用“这段时间里有百分之多少在干活”（见 GPUActivityReader 的说明）。
        // 第一次读只有基准、还算不出占比，这一次就不给显卡读数，免得把驱动的瞬时值混进曲线。
        s.gpu = GPUReader.read()
        if gpuActivity.available {
            if let a = gpuActivity.read() { s.gpu?.utilization = a } else { s.gpu = nil }
        }
        s.load = SystemReader.loadAverage()
        s.processCount = SystemReader.processCount()
        s.uptime = SystemReader.uptime()
        s.sensors = smc.read()

        if now - lastSlowTime >= Self.slowInterval || lastSlowTime == 0 {
            lastSlowTime = now
            volumes = DiskReader.volumes()
            battery = BatteryReader.read()
            wifi = WiFiReader.read()
        }
        s.volumes = volumes
        s.battery = battery
        s.wifi = wifi

        if now - lastHeavyTime >= Self.heavyInterval - 0.05 {
            lastHeavyTime = now
            if let p = power.read(now: now) { lastPower = p }
        }
        s.power = lastPower
        // 进程列表只在“进程”页开着时才读（要另起一个 ps 进程，是最费的一项），间隔不短于 2 秒。
        if processes {
            if now - lastProcTime >= Self.processInterval - 0.05 {
                lastProcTime = now
                if let p = procs.sample(now: now, topCount: 40) { lastProcesses = p }
            }
            s.processes = lastProcesses
        } else if lastProcTime != 0 {
            procs.reset(); lastProcesses = nil; lastProcTime = 0
        }
        return s
    }
}
