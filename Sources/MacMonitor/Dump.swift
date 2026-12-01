import Foundation
import MonitorCore

/// 自检：不开界面，采两次（间隔 1 秒）把全部读数打印出来，用来和系统工具对照。
enum Dump {
    /// 自检：每个读取器连读 n 次，报告平均每次用掉多少 CPU 时间（本进程用户态 + 内核态）。
    static func bench(n: Int = 50) {
        func cpuNow() -> Double {
            var u = rusage()
            getrusage(RUSAGE_SELF, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        func time(_ name: String, _ body: () -> Void) {
            body()
            let a = cpuNow()
            for _ in 0..<n { body() }
            print(String(format: "%@  %.3f 毫秒/次", name.padding(toLength: 14, withPad: " ", startingAt: 0), (cpuNow() - a) / Double(n) * 1000))
        }
        let cpu = CPUReader(), mem = MemoryReader(), net = NetworkReader(), disk = DiskReader(), smc = SMCReader(), power = PowerReader()
        time("处理器") { _ = cpu.read() }
        time("负载+进程数") { _ = SystemReader.loadAverage(); _ = SystemReader.processCount(); _ = SystemReader.uptime() }
        time("内存") { _ = mem.read(dt: 1) }
        time("图形处理器") { _ = GPUReader.read() }
        time("网络") { _ = net.read(dt: 1) }
        time("磁盘读写") { _ = disk.read(dt: 1) }
        time("温度风扇") { _ = smc.read() }
        var t = 0.0
        time("功耗频率") { t += 1; _ = power.read(now: t) }
        time("电池") { _ = BatteryReader.read() }
        time("磁盘容量") { _ = DiskReader.volumes() }
        let s = SystemSampler()
        time("后台一次采样") { t += 1; _ = s.sample(now: t, detail: false) }
    }

    static func run(channels: Bool) {
        let s = SystemSampler()
        if CommandLine.arguments.contains("--temps") {
            let smc = SMCReader()
            for _ in 0..<12 {
                print(smc.rawTemperatures().map { "\($0.key)=" + ($0.value.map { String(format: "%.0f", $0) } ?? "nil") }.joined(separator: " "))
                Thread.sleep(forTimeInterval: 0.5)
            }
            return
        }
        if channels {
            print("频率档位（MHz） 能效核:", s.frequencyTables.e.map { Int($0) })
            print("频率档位（MHz） 性能核:", s.frequencyTables.p.map { Int($0) })
            print("温度键 CPU:", s.temperatureKeys.cpu, " GPU:", s.temperatureKeys.gpu)
            if CommandLine.arguments.contains("--energy") { for c in s.energyDeltas(seconds: 2) { print(c) }; return }
            for c in s.powerChannels { print(c) }
            return
        }
        _ = s.sample(detail: true, processes: true)
        Thread.sleep(forTimeInterval: 1)
        let x0 = s.sample(detail: true, processes: true)
        Thread.sleep(forTimeInterval: 2)
        let x = s.sample(detail: true, processes: true)
        let y = x
        _ = x0
        let m = s.machine
        print("机器: \(m.model) [\(m.modelCode)] · \(m.chip) · \(m.performanceCores) 性能核 + \(m.efficiencyCores) 能效核 · \(Fmt.bytes(m.memoryBytes, binary: true)) · \(m.osVersion)")
        if let u = x.uptime { print("已开机: \(Fmt.duration(u))") }
        if let c = x.cpu {
            print(String(format: "CPU: 用户 %.1f%% 系统 %.1f%% 空闲 %.1f%%", c.user, c.system, c.idle))
            print("各核: " + c.cores.map { String(format: "%.0f", $0.busy) }.joined(separator: " "))
        }
        print("负载: \(x.load.map { String(format: "%.2f", $0) }.joined(separator: " "))  进程数: \(x.processCount ?? -1)")
        if let me = x.memory {
            print("内存: 已用 \(Fmt.bytes(me.used, binary: true)) / \(Fmt.bytes(me.total, binary: true))（App \(Fmt.bytes(me.app, binary: true))，联动 \(Fmt.bytes(me.wired, binary: true))，压缩 \(Fmt.bytes(me.compressed, binary: true))，缓存 \(Fmt.bytes(me.cached, binary: true))，空闲 \(Fmt.bytes(me.free, binary: true))）")
            print("交换区: \(Fmt.bytes(me.swapUsed, binary: true)) / \(Fmt.bytes(me.swapTotal, binary: true))  压力等级: \(me.pressureLevel)")
        }
        if let g = x.gpu {
            print(String(format: "GPU: %@ %.0f%%  在用显存 %@", g.name, g.utilization, g.memoryInUse.map { Fmt.bytes($0, binary: true) } ?? "—"))
        }
        if let n = x.net {
            print("网络: ↓ \(Fmt.rate(n.rateIn)) ↑ \(Fmt.rate(n.rateOut))  启动以来 ↓ \(Fmt.bytes(n.totalIn)) ↑ \(Fmt.bytes(n.totalOut))")
            for i in n.interfaces { print("  \(i.displayName) (\(i.name)) \(i.ipv4)") }
        }
        if let d = x.disk { print("磁盘: 读 \(Fmt.rate(d.readRate)) 写 \(Fmt.rate(d.writeRate))  累计 读 \(Fmt.bytes(d.totalRead)) 写 \(Fmt.bytes(d.totalWritten))") }
        for v in x.volumes { print("  卷 \(v.name): 共 \(Fmt.bytes(v.total)) 可用 \(Fmt.bytes(v.available)) \(v.isInternal ? "内置" : "外接")") }
        if let b = x.battery {
            print("电池: \(Int(b.percent))% 充电中=\(b.isCharging) 接电源=\(b.externalConnected) 循环 \(b.cycleCount ?? -1) 次 容量 \(b.rawMaxCapacity ?? -1)/\(b.designCapacity ?? -1) mAh 温度 \(b.temperature ?? -1)°C 电压 \(b.voltage ?? -1) V 电流 \(b.amperage ?? -1) A 适配器 \(b.adapterWatts ?? -1) W \(b.adapterName ?? "")")
        }
        let se = x.sensors
        print("温度: CPU 平均 \(se.cpuTempAverage.map { String(format: "%.1f", $0) } ?? "—") 最高 \(se.cpuTempMax.map { String(format: "%.1f", $0) } ?? "—")  GPU 平均 \(se.gpuTempAverage.map { String(format: "%.1f", $0) } ?? "—")")
        print("风扇: " + se.fans.map { String(format: "%.0f 转（%.0f–%.0f）", $0.rpm, $0.minRPM ?? -1, $0.maxRPM ?? -1) }.joined(separator: "  "))
        print("整机功耗: \(se.systemPower.map { String(format: "%.2f W", $0) } ?? "—")")
        if let p = x.power {
            func w(_ v: Double?) -> String { v.map { String(format: "%.2f W", $0) } ?? "—" }
            print("芯片功耗: CPU \(w(p.cpuWatts)) GPU \(w(p.gpuWatts)) ANE \(w(p.aneWatts))")
            print("频率: 能效核 \(p.efficiencyMHz.map(Fmt.frequency) ?? "—") 性能核 \(p.performanceMHz.map(Fmt.frequency) ?? "—")")
        }
        if let pr = y.processes {
            print("进程（按 CPU）:")
            for r in pr.byCPU { print(String(format: "  %6d %5.1f%% %@  %@", r.pid, r.cpu, Fmt.bytes(r.memory, binary: true), r.name)) }
            print("进程（按内存）:")
            for r in pr.byMemory { print(String(format: "  %6d %@  %@", r.pid, Fmt.bytes(r.memory, binary: true), r.name)) }
        }
    }
}
