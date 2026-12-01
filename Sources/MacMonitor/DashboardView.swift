import AppKit
import MonitorCore

/// 窗口内容。界面对照 Windows 11 任务管理器：最左是图标栏（进程 / 性能），内容区是一块卡片；
/// “性能”页左边一列设备（各带一张小图），右边是选中设备的大图和参数。电源、传感器两页是 Mac 才有的，用同一套样式。
/// 术语用任务管理器中文版和苹果“活动监视器”的标准叫法。
///
/// 整个界面是一个视图直接画，不用 SwiftUI：perf-kline 实测 SwiftUI 每秒重新布局整屏约占 4% CPU。
final class DashboardView: NSView {
    enum Tab: Int { case performance, processes }
    enum Page: Int, CaseIterable { case cpu, memory, gpu, disk, network, power, sensors }

    private let store: Store
    private let machine: MachineInfo
    private let kinds: [CoreKind]
    private let maxMHz: (e: Double, p: Double)

    var tab: Tab { didSet { UserDefaults.standard.set(tab.rawValue, forKey: "tab"); needsDisplay = true; onTabChange?() } }
    var onTabChange: (() -> Void)?
    var page: Page { didSet { UserDefaults.standard.set(page.rawValue, forKey: "page"); needsDisplay = true } }
    private var sortByMemory = false { didSet { needsDisplay = true } }
    /// 每次画的时候登记“哪块区域点了做什么”，鼠标按下时查这张表。
    private var hits: [(rect: NSRect, action: () -> Void)] = []

    init(store: Store) {
        self.store = store
        machine = store.sampler.machine
        kinds = store.sampler.coreKinds
        let t = store.sampler.frequencyTables
        maxMHz = (t.e.max() ?? 0, t.p.max() ?? 0)
        tab = Tab(rawValue: UserDefaults.standard.integer(forKey: "tab")) ?? .performance
        page = Page(rawValue: UserDefaults.standard.integer(forKey: "page")) ?? .cpu
        super.init(frame: NSRect(x: 0, y: 0, width: 1180, height: 772))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hits.first { $0.rect.contains(p) }?.action()
    }

    override func keyDown(with event: NSEvent) {
        guard tab == .performance else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 125: page = Page(rawValue: min(Page.allCases.count - 1, page.rawValue + 1))!   // ↓
        case 126: page = Page(rawValue: max(0, page.rawValue - 1))!                          // ↑
        default: super.keyDown(with: event)
        }
    }

    // MARK: 画图的小工具

    private enum Align { case left, right }

    /// 把 top 按比例 t 盖在 base 上，算成一个不透明的颜色。
    /// 大面积的半透明叠色很费（实测曲线图占每帧绘制的近一半），所以底色、网格、曲线下的填充都先算成不透明色再画。
    private var mixCache: [String: NSColor] = [:]
    private func mix(_ base: NSColor, _ top: NSColor, _ t: CGFloat) -> NSColor {
        let key = "\(ObjectIdentifier(base).hashValue)-\(ObjectIdentifier(top).hashValue)-\(t)-\(isDark)"
        if let c = mixCache[key] { return c }
        guard let b = base.usingColorSpace(.sRGB), let c = top.usingColorSpace(.sRGB) else { return top.withAlphaComponent(t) }
        let m = NSColor(srgbRed: b.redComponent + (c.redComponent - b.redComponent) * t,
                        green: b.greenComponent + (c.greenComponent - b.greenComponent) * t,
                        blue: b.blueComponent + (c.blueComponent - b.blueComponent) * t, alpha: 1)
        mixCache[key] = m
        return m
    }

    @discardableResult
    private func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor,
                      align: Align = .left, maxWidth: CGFloat? = nil) -> CGFloat {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let str = s as NSString
        if let maxWidth {
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingMiddle
            p.alignment = align == .right ? .right : .left
            attrs[.paragraphStyle] = p
            let h = ceil(font.ascender - font.descender + font.leading) + 2
            str.draw(in: NSRect(x: align == .right ? x - maxWidth : x, y: y, width: maxWidth, height: h), withAttributes: attrs)
            return maxWidth
        }
        let w = ceil(str.size(withAttributes: attrs).width)
        str.draw(at: NSPoint(x: align == .right ? x - w : x, y: y), withAttributes: attrs)
        return w
    }

    private func fill(_ r: NSRect, _ c: NSColor) { c.setFill(); r.fill() }

    private struct Series {
        var values: [Double]
        var dashed = false
        var filled = true
    }

    /// 带边框的曲线图。最新的点在最右边。gridX / gridY 是竖 / 横网格线的格数，0 表示不画。
    private func plot(_ r: NSRect, _ series: [Series], max maxValue: Double, color: NSColor, gridX: Int = 10, gridY: Int = 4, lineWidth: CGFloat = 1.3) {
        let back = mix(Theme.card, color, 0.05)
        fill(r, back)
        let gridColor = mix(Theme.card, color, 0.2)
        func drawGrid() {
            guard gridX > 0 || gridY > 0 else { return }
            gridColor.setFill()
            for i in 1..<Swift.max(1, gridX) { NSRect(x: (r.minX + r.width * CGFloat(i) / CGFloat(gridX)).rounded(), y: r.minY, width: 1, height: r.height).fill() }
            for i in 1..<Swift.max(1, gridY) { NSRect(x: r.minX, y: (r.minY + r.height * CGFloat(i) / CGFloat(gridY)).rounded(), width: r.width, height: 1).fill() }
        }
        var gridDrawn = false
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r).addClip()
        if maxValue > 0 {
            let step = r.width / CGFloat(Store.historyCount - 1)
            for s in series where s.values.count >= 2 {
                let n = s.values.count
                let path = NSBezierPath()
                for (i, v) in s.values.enumerated() {
                    let p = NSPoint(x: r.maxX - CGFloat(n - 1 - i) * step,
                                    y: r.maxY - CGFloat(Swift.min(1, Swift.max(0, v / maxValue))) * (r.height - 1))
                    if i == 0 { path.move(to: p) } else { path.line(to: p) }
                }
                if s.filled {
                    let area = path.copy() as! NSBezierPath
                    area.line(to: NSPoint(x: r.maxX, y: r.maxY))
                    area.line(to: NSPoint(x: r.maxX - CGFloat(n - 1) * step, y: r.maxY))
                    area.close()
                    mix(back, color, 0.16).setFill()
                    area.fill()
                    drawGrid()      // 网格画在填充之上，否则会被盖住
                    gridDrawn = true
                }
                if !gridDrawn { drawGrid(); gridDrawn = true }
                color.setStroke()
                path.lineWidth = lineWidth
                path.lineJoinStyle = .round
                if s.dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
                path.stroke()
            }
        }
        if !gridDrawn { drawGrid() }
        NSGraphicsContext.restoreGraphicsState()
        color.setStroke()
        let border = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    private func watts(_ v: Double?, digits: Int = 1) -> String { v.map { String(format: "%.\(digits)f W", $0) } ?? "—" }
    private func degrees(_ v: Double?) -> String { v.map { String(format: "%.0f °C", $0) } ?? "—" }
    private func gb(_ v: Double) -> String { Fmt.bytes(v, binary: true) }

    /// 历史曲线覆盖多长时间。
    private var spanLabel: String {
        let sec = Double(Store.historyCount) * store.interval
        // 60 秒写成“60 秒”，和任务管理器的写法一致。
        if sec > 60, sec.truncatingRemainder(dividingBy: 60) == 0 { return String(format: "%.0f 分钟", sec / 60) }
        return sec < 180 ? String(format: "%.0f 秒", sec) : String(format: "%.1f 分钟", sec / 60)
    }

    // MARK: 总布局

    static let railW: CGFloat = 48
    static let headerH: CGFloat = 46

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    private var iconCache: [String: NSImage] = [:]

    private func icon(_ name: String, color: NSColor, key: String) -> NSImage? {
        let k = "\(name)-\(key)-\(isDark)"
        if let i = iconCache[k] { return i }
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular).applying(.init(paletteColors: [color]))
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        iconCache[k] = img
        return img
    }

    /// 量开销时用：设了环境变量 MM_STATS=文件路径，就把“画了多少次”写进那个文件，
    /// 用来确认测量期间窗口真的在画（被别的窗口挡住时系统不画，那样量出来的数不算数）。
    private static let statsPath = ProcessInfo.processInfo.environment["MM_STATS"]
    private var drawCount = 0

    override func draw(_ dirtyRect: NSRect) {
        if let p = Self.statsPath { drawCount += 1; try? "\(drawCount)\n".write(toFile: p, atomically: false, encoding: .utf8) }
        hits.removeAll(keepingCapacity: true)
        fill(bounds, Theme.bg)
        let W = bounds.width, H = bounds.height
        let rail = Self.railW

        // 最左边的图标栏：进程、性能（任务管理器的顺序）。选中项有底色和一条小竖条。
        var iy: CGFloat = 8
        for (t, symbol) in [(Tab.processes, "square.grid.2x2"), (Tab.performance, "waveform.path.ecg")] {
            let rr = NSRect(x: 4, y: iy, width: rail - 8, height: 36)
            if tab == t {
                Theme.sel.setFill()
                NSBezierPath(roundedRect: rr, xRadius: 4, yRadius: 4).fill()
                Theme.pill.setFill()
                NSBezierPath(roundedRect: NSRect(x: 4, y: iy + 10, width: 3, height: 16), xRadius: 1.5, yRadius: 1.5).fill()
            }
            if let img = icon(symbol, color: Theme.text, key: "nav") {
                let sz = img.size
                img.draw(in: NSRect(x: (rail - sz.width) / 2, y: iy + (36 - sz.height) / 2, width: sz.width, height: sz.height),
                         from: .zero, operation: .sourceOver, fraction: tab == t ? 1 : 0.8, respectFlipped: true, hints: nil)
            }
            hits.append((rr, { [weak self] in self?.tab = t }))
            iy += 40
        }

        // 内容区：一块左上角是圆角的卡片。
        let card = NSRect(x: rail, y: 0, width: W - rail, height: H)
        let shape = NSBezierPath()
        shape.move(to: NSPoint(x: card.minX, y: card.maxY))
        shape.line(to: NSPoint(x: card.minX, y: card.minY + 8))
        shape.appendArc(withCenter: NSPoint(x: card.minX + 8, y: card.minY + 8), radius: 8, startAngle: 180, endAngle: 270)
        shape.line(to: NSPoint(x: card.maxX, y: card.minY))
        shape.line(to: NSPoint(x: card.maxX, y: card.maxY))
        shape.close()
        Theme.card.setFill()
        shape.fill()
        Theme.line.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        // 页眉：页面名字，右边是机器信息。
        text(tab == .performance ? "性能" : "进程", card.minX + 16, 14, Fonts.pageName, Theme.text)
        text("\(machine.model)  ·  \(machine.osVersion)", W - 20, 15, Fonts.body, Theme.muted, align: .right)
        fill(NSRect(x: card.minX + 1, y: Self.headerH - 1, width: card.width - 1, height: 1), Theme.line)

        guard let s = store.snapshot else {
            text("正在读取…", card.minX + 16, Self.headerH + 20, Fonts.body, Theme.muted)
            return
        }
        let content = NSRect(x: card.minX + 1, y: Self.headerH, width: card.width - 1, height: H - Self.headerH)
        switch tab {
        case .performance:
            let sideW: CGFloat = 226
            drawSidebar(s, NSRect(x: content.minX, y: content.minY, width: sideW, height: content.height))
            drawDetail(detail(for: page, s), NSRect(x: content.minX + sideW + 20, y: content.minY + 14, width: content.width - sideW - 44, height: content.height - 30))
        case .processes:
            drawProcesses(s, content)
        }
    }

    // MARK: 侧栏

    private func drawSidebar(_ s: Snapshot, _ r: NSRect) {
        var y = r.minY + 6
        let rowH: CGFloat = 62
        for p in Page.allCases {
            let item = sidebarItem(p, s)
            let rr = NSRect(x: r.minX + 5, y: y, width: r.width - 6, height: rowH - 2)
            if p == page {
                Theme.sel.setFill()
                NSBezierPath(roundedRect: rr, xRadius: 4, yRadius: 4).fill()
                Theme.pill.setFill()
                NSBezierPath(roundedRect: NSRect(x: rr.minX, y: rr.midY - 8, width: 3, height: 16), xRadius: 1.5, yRadius: 1.5).fill()
            }
            let tx = r.minX + 88
            plot(NSRect(x: r.minX + 16, y: y + 10, width: 60, height: 40), item.series, max: item.max, color: item.color, gridX: 0, gridY: 0, lineWidth: 1)
            text(item.title, tx, y + 7, Fonts.item, Theme.text, maxWidth: r.maxX - tx - 6)
            text(item.line1, tx, y + 25, Fonts.small, Theme.muted, maxWidth: r.maxX - tx - 6)
            text(item.line2, tx, y + 39, Fonts.small, Theme.muted, maxWidth: r.maxX - tx - 6)
            hits.append((rr, { [weak self] in self?.page = p }))
            y += rowH
        }
    }

    private struct SidebarItem { var title, line1, line2: String; var color: NSColor; var series: [Series]; var max: Double }

    private func sidebarItem(_ p: Page, _ s: Snapshot) -> SidebarItem {
        switch p {
        case .cpu:
            let f = s.power?.performanceMHz.map(Fmt.frequency) ?? ""
            return SidebarItem(title: "CPU", line1: s.cpu.map { Fmt.percent($0.busy) + (f.isEmpty ? "" : "  \(f)") } ?? "—", line2: degrees(s.sensors.cpuTempMax),
                               color: Theme.cpu, series: [Series(values: store.cpu.values)], max: 100)
        case .memory:
            return SidebarItem(title: "内存", line1: s.memory.map { "\(gb($0.used)) / \(gb($0.total))" } ?? "—", line2: s.memory.map { Fmt.percent($0.usedPercent) } ?? "",
                               color: Theme.memory, series: [Series(values: store.memory.values)], max: 100)
        case .gpu:
            return SidebarItem(title: "GPU", line1: s.gpu.map { Fmt.percent($0.utilization) } ?? "—", line2: degrees(s.sensors.gpuTempMax),
                               color: Theme.gpu, series: [Series(values: store.gpu.values)], max: 100)
        case .disk:
            return SidebarItem(title: "磁盘", line1: s.disk.map { "读取 \(Fmt.rate($0.readRate))" } ?? "—", line2: s.disk.map { "写入 \(Fmt.rate($0.writeRate))" } ?? "",
                               color: Theme.disk, series: [Series(values: store.diskRead.values), Series(values: store.diskWrite.values, dashed: true, filled: false)],
                               max: Fmt.niceCeiling(Swift.max(store.diskRead.max, store.diskWrite.max), floor: 1_000_000))
        case .network:
            return SidebarItem(title: primaryInterface(s)?.displayName ?? "网络", line1: s.net.map { "接收 \(Fmt.rate($0.rateIn))" } ?? "—", line2: s.net.map { "发送 \(Fmt.rate($0.rateOut))" } ?? "",
                               color: Theme.network, series: [Series(values: store.netIn.values), Series(values: store.netOut.values, dashed: true, filled: false)],
                               max: Fmt.niceCeiling(Swift.max(store.netIn.max, store.netOut.max), floor: 10_000))
        case .power:
            let batt = s.battery.map { "电池 \(Int($0.percent))%" } ?? ""
            return SidebarItem(title: "电源", line1: watts(s.sensors.systemPower), line2: batt,
                               color: Theme.power, series: [Series(values: store.power.values)], max: Fmt.niceCeiling(store.power.max, floor: 20))
        case .sensors:
            let fan = s.sensors.fans.isEmpty ? "" : "风扇 " + (s.sensors.fans.map(\.rpm).max()! < 1 ? "停转" : String(format: "%.0f RPM", s.sensors.fans.map(\.rpm).max()!))
            return SidebarItem(title: "传感器", line1: "CPU " + degrees(s.sensors.cpuTempMax), line2: fan,
                               color: Theme.sensor, series: [Series(values: store.cpuTemp.values, filled: false)], max: 110)
        }
    }

    private func primaryInterface(_ s: Snapshot) -> InterfaceReading? {
        s.net?.interfaces.first { $0.name.hasPrefix("en") } ?? s.net?.interfaces.first
    }

    // MARK: 右侧详情

    private enum Extra { case none, cores(CPUReading), composition(MemoryReading), volumes([VolumeInfo]) }

    private struct Detail {
        var title: String
        var subtitle: String
        var caption: String         // 图左上角：画的是什么
        var scale: String           // 图右上角：纵轴上限
        var color: NSColor
        var series: [Series]
        var max: Double
        var big: [(String, String)] = []    // 大号参数
        var list: [(String, String)] = []   // 右侧小字参数
        var extra: Extra = .none
        var cores: CPUReading?
    }

    /// CPU 页的图：false = 总体利用率，true = 逻辑处理器（和任务管理器一样在图上点右键切换）。
    private var logicalView = UserDefaults.standard.bool(forKey: "logicalView") {
        didSet { UserDefaults.standard.set(logicalView, forKey: "logicalView"); needsDisplay = true }
    }
    private var graphRect = NSRect.zero

    override func menu(for event: NSEvent) -> NSMenu? {
        guard tab == .performance, page == .cpu, graphRect.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        let m = NSMenu()
        let head = NSMenuItem(title: "将图形更改为", action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.addItem(head)
        for (title, on) in [("总体利用率", false), ("逻辑处理器", true)] {
            let item = NSMenuItem(title: title, action: #selector(pickGraph(_:)), keyEquivalent: "")
            item.target = self
            item.tag = on ? 1 : 0
            item.state = logicalView == on ? .on : .off
            m.addItem(item)
        }
        return m
    }

    @objc private func pickGraph(_ sender: NSMenuItem) { logicalView = sender.tag == 1 }

    private func detail(for p: Page, _ s: Snapshot) -> Detail {
        switch p {
        case .cpu:
            var d = Detail(title: "CPU", subtitle: machine.chip, caption: logicalView ? "% 利用率 · 逻辑处理器" : "% 利用率", scale: "100%", color: Theme.cpu,
                           series: [Series(values: store.cpu.values), Series(values: store.cpuSystem.values, dashed: true, filled: false)], max: 100)
            if let c = s.cpu {
                d.big = [("利用率", Fmt.percent(c.busy)), ("速度", s.power?.performanceMHz.map(Fmt.frequency) ?? "—"), ("", ""),
                         ("进程", s.processCount.map(String.init) ?? "—"), ("用户", Fmt.percent(c.user)), ("系统", Fmt.percent(c.system)),
                         ("正常运行时间", s.uptime.map(Fmt.clock) ?? "—")]
                if !logicalView { d.extra = .none }
                d.cores = c
            }
            d.list = [("最高速度", maxMHz.p > 0 ? Fmt.frequency(maxMHz.p) : "—"), ("内核", "\(kinds.count)"),
                      ("性能核心", "\(machine.performanceCores)"), ("能效核心", "\(machine.efficiencyCores)"),
                      ("能效核心速度", s.power?.efficiencyMHz.map(Fmt.frequency) ?? "—"),
                      ("温度（最热核心）", degrees(s.sensors.cpuTempMax)),
                      ("平均负载", s.load.count == 3 ? s.load.map { String(format: "%.2f", $0) }.joined(separator: "  ") : "—")]
            return d

        case .memory:
            var d = Detail(title: "内存", subtitle: gb(machine.memoryBytes), caption: "内存使用量", scale: gb(machine.memoryBytes), color: Theme.memory,
                           series: [Series(values: store.memory.values)], max: 100)
            if let m = s.memory {
                d.big = [("使用中", gb(m.used)), ("已压缩", gb(m.compressed)), ("可用", gb(m.free + m.cached)),
                         ("已使用的交换", gb(m.swapUsed)), ("交换空间", m.swapTotal > 0 ? gb(m.swapTotal) : "未启用"), ("已缓存", gb(m.cached)),
                         ("App 内存", gb(m.app)), ("联动内存", gb(m.wired))]
                let pressure = m.pressureLevel == 4 ? "严重" : m.pressureLevel == 2 ? "警告" : m.pressureLevel == 1 ? "正常" : "—"
                d.list = [("物理内存", gb(m.total)), ("内存压力", pressure), ("使用率", Fmt.percent(m.usedPercent)),
                          ("换出速率", m.swapOutRate.map(Fmt.rate) ?? "—"), ("换入速率", m.swapInRate.map(Fmt.rate) ?? "—")]
                d.extra = .composition(m)
            }
            return d

        case .gpu:
            var d = Detail(title: "GPU", subtitle: s.gpu?.name ?? "", caption: "% 利用率", scale: "100%", color: Theme.gpu,
                           series: [Series(values: store.gpu.values)], max: 100)
            if let g = s.gpu {
                d.big = [("利用率", Fmt.percent(g.utilization)), ("已用显存", g.memoryInUse.map(gb) ?? "—"), ("温度", degrees(s.sensors.gpuTempMax)),
                         ("功耗", watts(s.power?.gpuWatts, digits: 2))]
                d.list = [("已分配显存", g.memoryAllocated.map(gb) ?? "—"), ("显存类型", "与内存共用")]
            }
            return d

        case .disk:
            let top = Fmt.niceCeiling(Swift.max(store.diskRead.max, store.diskWrite.max), floor: 1_000_000)
            var d = Detail(title: "磁盘", subtitle: s.volumes.first?.name ?? "", caption: "传输速率（实线：读取　虚线：写入）", scale: Fmt.rate(top), color: Theme.disk,
                           series: [Series(values: store.diskRead.values), Series(values: store.diskWrite.values, dashed: true, filled: false)], max: top)
            if let io = s.disk {
                d.big = [("读取速度", Fmt.rate(io.readRate)), ("写入速度", Fmt.rate(io.writeRate))]
                if let v = s.volumes.first {
                    d.big += [("可用", Fmt.bytes(v.available)), ("已使用", Fmt.bytes(v.used)), ("容量", Fmt.bytes(v.total))]
                    d.list.append(("使用率", Fmt.percent(v.total > 0 ? v.used / v.total * 100 : 0)))
                    d.list.append(("类型", v.isInternal ? "内置" : "外接"))
                }
                d.list += [("开机以来读取", Fmt.bytes(io.totalRead)), ("开机以来写入", Fmt.bytes(io.totalWritten))]
            }
            d.extra = .volumes(s.volumes)
            return d

        case .network:
            let top = Fmt.niceCeiling(Swift.max(store.netIn.max, store.netOut.max), floor: 10_000)
            let itf = primaryInterface(s)
            var d = Detail(title: itf?.displayName ?? "网络", subtitle: itf?.name ?? "", caption: "吞吐量（实线：接收　虚线：发送）", scale: Fmt.rate(top), color: Theme.network,
                           series: [Series(values: store.netIn.values), Series(values: store.netOut.values, dashed: true, filled: false)], max: top)
            if let n = s.net {
                d.big = [("接收", Fmt.rate(n.rateIn)), ("发送", Fmt.rate(n.rateOut)), ("", ""),
                         ("本次运行已接收", Fmt.bytes(n.totalIn)), ("本次运行已发送", Fmt.bytes(n.totalOut))]
                for i in n.interfaces.prefix(4) {
                    d.list.append((i.name == itf?.name ? "IPv4 地址" : "\(i.displayName) \(i.name)", i.ipv4))
                }
                if let i = itf { d.list.insert(("接口", i.name), at: 0) }
                // Wi‑Fi 连接参数（任务管理器的 Wi‑Fi 页也列连接类型和信号）；只在当前显示的接口就是无线网卡时列。
                if let w = s.wifi, w.interface == itf?.name {
                    d.list.append(("连接类型", w.phyMode ?? "—"))
                    if let c = w.channel { d.list.append(("信道", c)) }
                    if let v = w.rssi { d.list.append(("信号强度", "\(v) dBm")) }
                    if let v = w.noise { d.list.append(("噪声", "\(v) dBm")) }
                    if let v = w.transmitRate { d.list.append(("发送速率", String(format: "%.0f Mbps", v))) }
                }
            }
            return d

        case .power:
            let top = Fmt.niceCeiling(store.power.max, floor: 20)
            var d = Detail(title: "电源", subtitle: s.battery.map { b in
                "电池 \(Int(b.percent))%  ·  " + (b.isCharging ? "正在充电" : b.externalConnected ? (b.fullyCharged ? "已充满" : "已接电源，未充电") : "使用电池")
            } ?? "无电池", caption: "整机功耗", scale: String(format: "%.0f W", top), color: Theme.power,
                           series: [Series(values: store.power.values)], max: top)
            d.big = [("整机功耗", watts(s.sensors.systemPower)), ("CPU 功耗", watts(s.power?.cpuWatts)), ("GPU 功耗", watts(s.power?.gpuWatts, digits: 2))]
            if let b = s.battery {
                d.big += [("电池电量", "\(Int(b.percent))%"),
                          (b.batteryPower.map { $0 >= 0 ? "充电功率" : "放电功率" } ?? "电池功率", b.batteryPower.map { watts(abs($0)) } ?? "—"),
                          (b.isCharging ? "充满还需" : "剩余时间", b.timeRemainingMinutes.map { Fmt.duration(Double($0) * 60) } ?? "—")]
                d.list = [("循环次数", b.cycleCount.map { c in b.designCycleCount.map { "\(c) / \($0)" } ?? "\(c)" } ?? "—"),
                          ("最大容量", b.healthPercent.map { String(format: "%.1f%%", $0) } ?? "—"),
                          ("当前满充容量", b.rawMaxCapacity.map { String(format: "%.0f mAh", $0) } ?? "—"),
                          ("设计容量", b.designCapacity.map { String(format: "%.0f mAh", $0) } ?? "—"),
                          ("电压", b.voltage.map { String(format: "%.2f V", $0) } ?? "—"),
                          ("电流", b.amperage.map { String(format: "%.2f A", $0) } ?? "—"),
                          ("电源适配器", b.externalConnected ? (b.adapterWatts.map { String(format: "%.0f W", $0) } ?? "已连接") : "未连接")]
            }
            return d

        case .sensors:
            var d = Detail(title: "传感器", subtitle: machine.chip, caption: "温度（实线：CPU 最热核心　虚线：GPU 最热处）", scale: "110 °C", color: Theme.sensor,
                           series: [Series(values: store.cpuTemp.values, filled: false), Series(values: store.gpuTemp.values, dashed: true, filled: false)], max: 110)
            let se = s.sensors
            d.big = [("CPU（最热核心）", degrees(se.cpuTempMax)), ("GPU（最热处）", degrees(se.gpuTempMax)), ("", "")]
            func each(_ v: [Double]) -> String { v.isEmpty ? "—" : v.map { String(format: "%.0f", $0) }.joined(separator: " ") + " °C" }
            d.list = [("能效核心", each(se.efficiencyTemps)), ("性能核心", each(se.performanceTemps)), ("GPU", each(se.gpuTemps))]
            for (i, f) in se.fans.enumerated() {
                d.big.append(("风扇 \(i + 1)", f.rpm < 1 ? "停转" : String(format: "%.0f RPM", f.rpm)))
                if let lo = f.minRPM, let hi = f.maxRPM { d.list.append(("风扇 \(i + 1) 转速范围", String(format: "%.0f – %.0f RPM", lo, hi))) }
            }
            if se.fans.isEmpty { d.list.append(("风扇", "无")) }
            if let t = s.battery?.temperature { d.list.append(("电池温度", degrees(t))) }
            return d
        }
    }

    private func drawDetail(_ d: Detail, _ r: NSRect) {
        let x = r.minX, w = r.width
        var y = r.minY
        text(d.title, x, y, Fonts.title, Theme.text)
        text(d.subtitle, x + w, y + 9, Fonts.label, Theme.muted, align: .right, maxWidth: w - 220)
        y += 44
        text(d.caption, x, y, Fonts.small, Theme.muted)
        text(d.scale, x + w, y, Fonts.small, Theme.muted, align: .right)
        y += 17

        let extraH: CGFloat
        switch d.extra {
        case .none: extraH = 0
        case .cores: extraH = 150
        case .composition: extraH = 78
        case .volumes(let v): extraH = v.isEmpty ? 0 : 26 + CGFloat(Swift.min(3, v.count)) * 30
        }
        let rows = CGFloat(Swift.max((d.big.count + 2) / 3, (d.list.count * 20 + 51) / 52, 1))
        let statsH = rows * 52
        let gh = Swift.max(90, r.maxY - y - 22 - extraH - statsH - 12)
        let gr = NSRect(x: x, y: y, width: w, height: gh)
        graphRect = gr
        if let c = d.cores, logicalView { drawCores(c, gr) } else { plot(gr, d.series, max: d.max, color: d.color) }
        y += gh + 4
        text(spanLabel, x, y, Fonts.small, Theme.muted)
        text("0", x + w, y, Fonts.small, Theme.muted, align: .right)
        y += 24

        switch d.extra {
        case .none: break
        case .cores: break
        case .composition(let m): drawComposition(m, x: x, y: y, w: w)
        case .volumes(let v): drawVolumes(v, x: x, y: y, w: w)
        }
        y += extraH

        // 左边大号参数（每行 3 个），右边小字参数。
        let listW: CGFloat = 330
        let colW = Swift.min(180, (w - listW - 24) / 3)
        for (i, item) in d.big.enumerated() where !item.0.isEmpty {
            let cx = x + CGFloat(i % 3) * colW, cy = y + CGFloat(i / 3) * 52
            text(item.0, cx, cy, Fonts.small, Theme.muted)
            text(item.1, cx, cy + 15, Fonts.value, Theme.text, maxWidth: colW - 10)
        }
        let lx = x + w - listW
        for (i, item) in d.list.enumerated() {
            let ly = y + CGFloat(i) * 20
            text(item.0 + ":", lx, ly, Fonts.body, Theme.muted)
            text(item.1, lx + 132, ly, Fonts.body, Theme.text, maxWidth: listW - 132)
        }
    }

    /// 每个逻辑处理器一张小图，铺满大图的位置（任务管理器的“逻辑处理器”视图）。
    /// 左上角的 E / P 是 Mac 才有的区分：能效核心 / 性能核心。
    private func drawCores(_ c: CPUReading, _ r: NSRect) {
        let n = c.cores.count
        guard n > 0, store.cores.count == n, kinds.count == n else { return }
        let rowsN = n <= 4 ? 1 : (n <= 16 ? 2 : 4)
        let cols = (n + rowsN - 1) / rowsN
        let gap: CGFloat = 5
        let cw = (r.width - gap * CGFloat(cols - 1)) / CGFloat(cols), ch = (r.height - gap * CGFloat(rowsN - 1)) / CGFloat(rowsN)
        var eNo = 0, pNo = 0
        for i in 0..<n {
            let rr = NSRect(x: r.minX + CGFloat(i % cols) * (cw + gap), y: r.minY + CGFloat(i / cols) * (ch + gap), width: cw, height: ch).integral
            plot(rr, [Series(values: store.cores[i].values)], max: 100, color: Theme.cpu, gridX: 4, gridY: 4, lineWidth: 1)
            let name: String
            if kinds[i] == .efficiency { eNo += 1; name = "E\(eNo)" } else { pNo += 1; name = "P\(pNo)" }
            text(name, rr.minX + 5, rr.minY + 3, Fonts.small, Theme.muted)
            text(Fmt.percent(c.cores[i].busy), rr.maxX - 5, rr.minY + 3, Fonts.small, Theme.text, align: .right)
        }
    }

    /// 内存构成条（任务管理器的“内存组合”）。
    private func drawComposition(_ m: MemoryReading, x: CGFloat, y: CGFloat, w: CGFloat) {
        text("内存组合", x, y, Fonts.small, Theme.muted)
        let segs: [(String, Double, NSColor)] = [
            ("App 内存", m.app, Theme.memory), ("联动内存", m.wired, Theme.memory.withAlphaComponent(0.6)),
            ("被压缩", m.compressed, Theme.memory.withAlphaComponent(0.32)), ("已缓存文件", m.cached, Theme.dim), ("空闲", m.free, Theme.track),
        ]
        let bar = NSRect(x: x, y: y + 20, width: w, height: 22)
        fill(bar, Theme.card)
        var sx = x
        for (i, seg) in segs.enumerated() {
            let sw = i == segs.count - 1 ? x + w - sx : w * CGFloat(seg.1 / Swift.max(1, m.total))
            fill(NSRect(x: sx, y: bar.minY, width: Swift.max(0, sw - 1), height: bar.height), seg.2)
            sx += sw
        }
        Theme.memory.setStroke()
        NSBezierPath(rect: bar.insetBy(dx: 0.5, dy: 0.5)).stroke()
        var lx = x
        for seg in segs {
            seg.2.setFill()
            NSRect(x: lx, y: y + 52, width: 8, height: 8).fill()
            lx += 13 + text("\(seg.0) \(gb(seg.1))", lx + 13, y + 48, Fonts.small, Theme.muted) + 18
        }
    }

    private func drawVolumes(_ vols: [VolumeInfo], x: CGFloat, y: CGFloat, w: CGFloat) {
        guard !vols.isEmpty else { return }
        text("宗卷", x, y, Fonts.small, Theme.muted)
        for (i, v) in vols.prefix(3).enumerated() {
            let yy = y + 22 + CGFloat(i) * 30
            text(v.name, x, yy, Fonts.body, Theme.text, maxWidth: 180)
            let bar = NSRect(x: x + 190, y: yy + 3, width: w - 190 - 250, height: 10)
            fill(bar, Theme.track)
            fill(NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(v.total > 0 ? v.used / v.total : 0), height: bar.height), Theme.disk)
            text("\(Fmt.bytes(v.used)) / \(Fmt.bytes(v.total))　可用 \(Fmt.bytes(v.available))", x + w, yy, Fonts.body, Theme.muted, align: .right)
        }
    }

    // MARK: 进程页

    /// 版式对照任务管理器的“进程”页：表头在列名上面用大字写合计，数值格子垫蓝色底，数值越大颜色越深。
    private func drawProcesses(_ s: Snapshot, _ r: NSRect) {
        let colW: CGFloat = 96
        let xMem = r.maxX - 28 - colW, xCPU = xMem - colW, xPID = xCPU - colW
        let headH: CGFloat = 52
        // 表头
        text("名称", r.minX + 16, r.minY + 30, Fonts.small, Theme.muted)
        text("PID", xPID + colW - 10, r.minY + 30, Fonts.small, Theme.muted, align: .right)
        for (isMem, x, total, name) in [(false, xCPU, s.cpu.map { Fmt.percent($0.busy) } ?? "—", "CPU"),
                                        (true, xMem, s.memory.map { Fmt.percent($0.usedPercent) } ?? "—", "内存")] {
            fill(NSRect(x: x, y: r.minY, width: 1, height: r.height), Theme.line)
            if sortByMemory == isMem { text("⌄", x + colW / 2 - 4, r.minY - 4, Fonts.small, Theme.muted) }
            text(total, x + colW - 10, r.minY + 9, Fonts.colTotal, Theme.text, align: .right)
            text(name, x + colW - 10, r.minY + 30, Fonts.small, Theme.muted, align: .right)
            hits.append((NSRect(x: x, y: r.minY, width: colW, height: headH), { [weak self] in self?.sortByMemory = isMem }))
        }
        fill(NSRect(x: xPID, y: r.minY, width: 1, height: r.height), Theme.line)
        fill(NSRect(x: xMem + colW, y: r.minY, width: 1, height: r.height), Theme.line)
        fill(NSRect(x: r.minX, y: r.minY + headH - 1, width: r.width, height: 1), Theme.line)

        var y = r.minY + headH
        guard let p = s.processes else {
            text("正在统计…", r.minX + 16, y + 10, Fonts.body, Theme.muted)
            return
        }
        let rowH: CGFloat = 26
        let rows = sortByMemory ? p.byMemory : p.byCPU
        let memTotal = Swift.max(1, s.memory?.total ?? 1)
        let shown = rows.prefix(Int((r.maxY - y - 30) / rowH))
        func heat(_ frac: Double) -> NSColor { Theme.pill.withAlphaComponent(0.14 + 0.5 * CGFloat(Swift.min(1, Swift.max(0, frac)))) }
        for row in shown {
            // 颜色深浅：CPU 按占一个核心的比例，内存按占物理内存比例的 10 倍（占到 10% 就是最深）。
            heat(row.cpu / 100).setFill()
            NSRect(x: xCPU + 1, y: y, width: colW - 1, height: rowH - 1).fill(using: .sourceOver)
            heat(row.memory / memTotal * 10).setFill()
            NSRect(x: xMem + 1, y: y, width: colW - 1, height: rowH - 1).fill(using: .sourceOver)
            text(row.name, r.minX + 16, y + 5, Fonts.body, Theme.text, maxWidth: xPID - r.minX - 40)
            text("\(row.pid)", xPID + colW - 10, y + 5, Fonts.body, Theme.muted, align: .right)
            text(String(format: "%.1f%%", row.cpu), xCPU + colW - 10, y + 5, Fonts.body, Theme.text, align: .right)
            text(gb(row.memory), xMem + colW - 10, y + 5, Fonts.body, Theme.text, align: .right)
            y += rowH
        }
        fill(NSRect(x: r.minX, y: r.maxY - 28, width: r.width, height: 28), Theme.card)
        fill(NSRect(x: r.minX, y: r.maxY - 28, width: r.width, height: 1), Theme.line)
        text("共 \(s.processCount ?? 0) 个进程，显示前 \(shown.count) 个。每个进程的 CPU 以一个核心为 100%（活动监视器的口径）；内存为常驻内存。不含 kernel_task。",
             r.minX + 16, r.maxY - 21, Fonts.small, Theme.muted)
    }
}
