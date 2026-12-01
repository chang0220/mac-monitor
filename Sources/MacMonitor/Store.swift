import Foundation
import MonitorCore

/// 定时采样，保存最新读数和各项历史。采样在后台线程，结果回到主线程。
final class Store {
    /// 曲线图横轴 60 个点：1 秒刷新时正好是 60 秒，和 Windows 任务管理器一致。
    /// 原来是 120 个点（2 分钟），同样每秒刷新，曲线每次只挪一半距离，用户 2026-11-30 反馈“感觉比 Windows 慢”。
    static let historyCount = 60
    /// 0.5 秒对应任务管理器的“高”，1 秒对应“正常”。
    static let intervals: [Double] = [0.5, 1, 2, 5]
    /// 默认 1 秒，和 Windows 任务管理器的“正常”档一致（用户 2026-11-29 要求加快）。
    static let defaultInterval = 1.0

    let sampler = SystemSampler()
    private let queue = DispatchQueue(label: "local.macmonitor.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var wantsDetail = false         // 只在 queue 上读写
    private var wantsProcesses = false

    private(set) var snapshot: Snapshot?
    private(set) var cpu = Ring(capacity: historyCount)
    private(set) var memory = Ring(capacity: historyCount)
    private(set) var gpu = Ring(capacity: historyCount)
    private(set) var netIn = Ring(capacity: historyCount)
    private(set) var netOut = Ring(capacity: historyCount)
    private(set) var diskRead = Ring(capacity: historyCount)
    private(set) var diskWrite = Ring(capacity: historyCount)
    private(set) var cpuSystem = Ring(capacity: historyCount)
    private(set) var cores: [Ring] = []
    // 下面三项和显卡利用率只在窗口可见时才有读数；窗口关掉再打开时从头记，免得把中间的空档画成连续的。
    private(set) var power = Ring(capacity: historyCount)
    private(set) var cpuTemp = Ring(capacity: historyCount)
    private(set) var gpuTemp = Ring(capacity: historyCount)
    private var lastDetailTime = 0.0

    var onUpdate: (() -> Void)?

    var interval: Double {
        didSet {
            UserDefaults.standard.set(interval, forKey: "interval")
            start()
        }
    }

    init() {
        let saved = UserDefaults.standard.double(forKey: "interval")
        interval = Self.intervals.contains(saved) ? saved : Self.defaultInterval
    }

    /// 窗口看得见时才读全部项目；只剩菜单栏时只读便宜的几项。进程列表只在“进程”页开着时读。
    func setWants(detail: Bool, processes: Bool) {
        queue.async { self.wantsDetail = detail; self.wantsProcesses = detail && processes }
    }

    func start() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        // 允许系统把唤醒时间挪动 10%，和别的定时器凑到一起，省电。
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(Int(interval * 100)))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let s = self.sampler.sample(detail: self.wantsDetail, processes: self.wantsProcesses)
            DispatchQueue.main.async { self.accept(s) }
        }
        timer = t
        t.resume()
    }

    private func accept(_ s: Snapshot) {
        snapshot = s
        if let c = s.cpu {
            cpu.push(c.busy)
            cpuSystem.push(c.system)
            if cores.count != c.cores.count { cores = c.cores.map { _ in Ring(capacity: Self.historyCount) } }
            for (i, u) in c.cores.enumerated() { cores[i].push(u.busy) }
        }
        if s.sensors.systemPower != nil || s.sensors.cpuTempMax != nil {
            if s.time - lastDetailTime > interval * 3 {
                power = Ring(capacity: Self.historyCount)
                cpuTemp = Ring(capacity: Self.historyCount)
                gpuTemp = Ring(capacity: Self.historyCount)
                gpu = Ring(capacity: Self.historyCount)
            }
            lastDetailTime = s.time
            if let p = s.sensors.systemPower { power.push(p) }
            if let t = s.sensors.cpuTempMax { cpuTemp.push(t) }
            if let t = s.sensors.gpuTempMax { gpuTemp.push(t) }
        }
        if let m = s.memory { memory.push(m.usedPercent) }
        if let g = s.gpu { gpu.push(g.utilization) }
        if let n = s.net { netIn.push(n.rateIn); netOut.push(n.rateOut) }
        if let d = s.disk { diskRead.push(d.readRate); diskWrite.push(d.writeRate) }
        onUpdate?()
    }
}
