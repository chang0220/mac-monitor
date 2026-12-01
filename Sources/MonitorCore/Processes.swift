import Foundation

public struct ProcessRow: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    /// 两次采样之间的 CPU 占用（一个核心 = 100%，多线程进程可以超过 100%，和“活动监视器”一致）。
    public var cpu: Double
    /// 常驻内存（RSS，进程此刻实际占着的物理内存）。和“活动监视器”的“内存”列算法不同，数值会有出入。
    public var memory: Double
}

public struct ProcessSnapshot: Sendable {
    public var byCPU: [ProcessRow]
    public var byMemory: [ProcessRow]
}

/// 用系统自带的 /bin/ps 读全部进程，两次的累计 CPU 时间相减得到占用。
///
/// 为什么用 ps 而不是直接调系统接口：普通程序读不到其他用户（root、窗口服务等）的进程，
/// 作者在 perf-kline 项目实测 881 个进程里有 299 个读不到；ps 有特权能读到全部，单次约 26 毫秒。
/// 所以只在窗口看得见时才采，且间隔不短于 4 秒。
public final class ProcessSampler {
    private var last: [Int32: (name: String, cpuSeconds: Double)] = [:]
    private var lastTime: Double?

    public init() {}

    public func sample(now: Double, topCount: Int = 8) -> ProcessSnapshot? {
        guard let (rows, psPid) = Self.runPS() else { return nil }
        // 名字带括号的是正在退出的进程，不计入；ps 自己也不计入。
        let cur = rows.filter { $0.pid != psPid && !$0.name.hasPrefix("(") }
        defer {
            last = Dictionary(cur.map { ($0.pid, ($0.name, $0.cpuSeconds)) }, uniquingKeysWith: { a, _ in a })
            lastTime = now
        }
        guard let lt = lastTime, now > lt else { return nil }
        return Self.rank(cur: cur, last: last, dt: now - lt, topCount: topCount)
    }

    /// 停止采样后再开始时，旧基准已经过时，清掉。
    public func reset() { last = [:]; lastTime = nil }

    static func rank(cur: [PSRow], last: [Int32: (name: String, cpuSeconds: Double)], dt: Double, topCount: Int) -> ProcessSnapshot {
        var all: [ProcessRow] = []
        all.reserveCapacity(cur.count)
        for r in cur {
            var cpu = 0.0
            // 进程号会被新进程重用，所以名字也要对得上才算同一个进程。
            if let o = last[r.pid], o.name == r.name, dt > 0 { cpu = max(0, r.cpuSeconds - o.cpuSeconds) / dt * 100 }
            all.append(ProcessRow(pid: r.pid, name: r.name, cpu: cpu, memory: r.rssBytes))
        }
        let byCPU = all.sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.pid < $1.pid }
        let byMem = all.sorted { $0.memory != $1.memory ? $0.memory > $1.memory : $0.pid < $1.pid }
        return ProcessSnapshot(byCPU: Array(byCPU.prefix(topCount)), byMemory: Array(byMem.prefix(topCount)))
    }

    struct PSRow { var pid: Int32; var cpuSeconds: Double; var rssBytes: Double; var name: String }

    static func runPS() -> ([PSRow], Int32)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,time=,rss=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
        return (parse(text), p.processIdentifier)
    }

    /// 解析 `ps -axo pid=,time=,rss=,comm=`。rss 的单位是 KB；comm 是可执行文件完整路径（可能含空格），只取最后一段。
    static func parse(_ text: String) -> [PSRow] {
        var out: [PSRow] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let t = parseCPUTime(String(parts[1])),
                  let rss = Double(parts[2]) else { continue }
            let path = String(parts[3]).trimmingCharacters(in: .whitespaces)
            let name = (path as NSString).lastPathComponent
            out.append(PSRow(pid: pid, cpuSeconds: t, rssBytes: rss * 1024, name: name.isEmpty ? path : name))
        }
        return out
    }

    /// ps 的 time 字段："分:秒.百分秒"，时间长了是 "时:分:秒.百分秒"，也可能带 "天-" 前缀。
    static func parseCPUTime(_ s: String) -> Double? {
        var rest = Substring(s)
        var days = 0.0
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let comps = rest.split(separator: ":")
        guard !comps.isEmpty, comps.count <= 3 else { return nil }
        var total = 0.0
        for c in comps {
            guard let v = Double(c) else { return nil }
            total = total * 60 + v
        }
        return days * 86400 + total
    }
}
