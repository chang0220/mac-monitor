import AppKit
import ServiceManagement
import MonitorCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let store = Store()
    private var window: NSWindow!
    private var dashboard: DashboardView!
    private var statusItem: NSStatusItem!
    private var lastStatusText = ""
    private var lastStatusTime = 0.0
    /// 试验用：环境变量 MM_STATUS_INTERVAL 可以临时改这个间隔，用来量菜单栏重画的开销。
    static let statusInterval = Double(ProcessInfo.processInfo.environment["MM_STATUS_INTERVAL"] ?? "") ?? 3.0
    private var screenAsleep = false
    private var intervalItems: [NSMenuItem] = []
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        buildWindow()
        buildStatusItem()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screenAsleep = true
            self?.visibilityChanged()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screenAsleep = false
            self?.visibilityChanged()
        }

        store.onUpdate = { [weak self] in self?.refresh() }
        store.start()
        // 带 --background 启动时只出现在菜单栏，不弹窗口。
        if !CommandLine.arguments.contains("--background") { showWindow() }
    }

    // MARK: 窗口

    private func buildWindow() {
        dashboard = DashboardView(store: store)
        dashboard.onTabChange = { [weak self] in self?.visibilityChanged() }
        dashboard.wantsLayer = true
        dashboard.layerContentsRedrawPolicy = .onSetNeedsDisplay
        let env = ProcessInfo.processInfo.environment
        // 整个视图每次都铺满底色，所以告诉系统这层不透明，合成时不用和下面的内容混色。
        // 实测（2026-11-30，1 秒刷新，窗口确实在画，各 3 轮 × 45 秒）：自身开销平均 1.93% → 1.69%。
        // 同时试过把图层改成 8 位色（contentsFormat = .RGBA8Uint），平均 1.99%，没有好处，没采用。
        dashboard.layer?.isOpaque = true
        if env["MM_ASYNC"] != nil { dashboard.layer?.drawsAsynchronously = true }   // 试验开关，默认关
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Mac 机况"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.bg
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 1060, height: 760)
        window.delegate = self
        // 标题栏和内容融在一起；内容整体下移，给红黄绿按钮留位置。
        let container = NSView()
        container.wantsLayer = true
        dashboard.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(dashboard)
        window.contentView = container
        NSLayoutConstraint.activate([
            dashboard.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            dashboard.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            dashboard.topAnchor.constraint(equalTo: container.topAnchor, constant: 28),
            dashboard.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        window.center()
        window.setFrameAutosaveName("main")
    }

    @objc func showWindow() {
        // 量开销的脚本会反复重启 App；设了 MM_NOACTIVATE 就只把窗口摆出来、不抢用户正在打字的焦点。
        if ProcessInfo.processInfo.environment["MM_NOACTIVATE"] != nil { window.orderFrontRegardless(); visibilityChanged(); return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(dashboard)
        visibilityChanged()
    }

    /// 窗口是不是真的有人能看见：没关、没最小化、没被别的窗口完全挡住、屏幕没熄。
    private var windowVisible: Bool {
        window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible) && !screenAsleep
    }

    private func visibilityChanged() {
        store.setWants(detail: windowVisible, processes: dashboard.tab == .processes)
        if windowVisible { dashboard.needsDisplay = true }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { visibilityChanged() }
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.visibilityChanged() }
    }
    func windowDidMiniaturize(_ notification: Notification) { visibilityChanged() }
    func windowDidDeminiaturize(_ notification: Notification) { visibilityChanged() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: 刷新

    private func refresh() {
        if windowVisible { dashboard.needsDisplay = true }
        guard !screenAsleep, let s = store.snapshot else { return }
        var items: [(label: String, value: String)] = []
        if let c = s.cpu { items.append(("CPU", String(format: "%.0f%%", c.busy))) }
        if let m = s.memory { items.append(("MEM", String(format: "%.0f%%", m.usedPercent))) }
        let t = items.map { $0.value }.joined(separator: " ")
        // 菜单栏每更新一次约 18–20 毫秒 CPU 时间，是后台开销的大头，所以内容没变不重设，且最多 3 秒更新一次
        // （用户 2026-11-30 同意从 2 秒放慢到 3 秒；实测后台开销 1.05%–1.25% → 0.75%–0.87%）。
        // 2026-11-30 抓调用栈确认：时间几乎全在系统里（NSStatusItem 给每块屏幕各画一份快照 + 提交），
        // 我们自己的代码只占 5% 左右。不更新菜单栏时后台开销只有 0.18%–0.25%，2 秒一次约 1.1%，5 秒一次约 0.6%。
        // 试过把菜单栏项的宽度固定住：试验版两组对比低了约 0.15 个百分点，做成正式实现后三轮（1.25% / 1.07% / 1.20%）
        // 和不固定时没有差别，好处没立住，没采用。
        let now = ProcessInfo.processInfo.systemUptime
        if t != lastStatusText, now - lastStatusTime >= Self.statusInterval - 0.1 {
            lastStatusTime = now
            lastStatusText = t
            statusItem.button?.image = StatusImage.make(items)
        }
    }

    // MARK: 菜单栏

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = StatusImage.make([("CPU", "–"), ("MEM", "–")])
        statusItem.button?.imagePosition = .imageOnly
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "打开窗口", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let head = NSMenuItem(title: "刷新间隔", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        for v in Store.intervals {
            let item = NSMenuItem(title: "每 \(v < 1 ? String(v) : String(Int(v))) 秒" + (v == Store.defaultInterval ? "（默认）" : ""), action: #selector(pickInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = v
            menu.addItem(item)
            intervalItems.append(item)
        }
        menu.addItem(.separator())
        loginItem = NSMenuItem(title: "登录时自动启动", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Mac 机况", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        for item in intervalItems {
            item.state = (item.representedObject as? Double) == store.interval ? .on : .off
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func pickInterval(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        store.interval = v
        dashboard.needsDisplay = true
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "没能更改“登录时自动启动”"
            a.informativeText = "可以到 系统设置 → 通用 → 登录项 里手动添加。\n\n系统返回的原因：\(error.localizedDescription)"
            a.runModal()
        }
    }

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "隐藏 Mac 机况", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Mac 机况", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "打开窗口", action: #selector(showWindow), keyEquivalent: "0").target = self
        winItem.submenu = winMenu
        main.addItem(winItem)
        NSApp.mainMenu = main
    }

    // MARK: 自检：把界面渲染成图片

    /// 不显示窗口，采几次数据后把仪表盘存成 PNG（用真实数据），给开发时核对界面用。
    func renderSnapshot(to path: String, dark: Bool) {
        let view = DashboardView(store: store)
        view.frame = NSRect(x: 0, y: 0, width: 1180, height: 772)
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--page"), i + 1 < a.count, let n = Int(a[i + 1]), let p = DashboardView.Page(rawValue: n) { view.page = p }
        view.tab = a.contains("--processes") ? .processes : .performance
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        store.setWants(detail: true, processes: true)
        var count = 0
        store.onUpdate = { [store] in
            count += 1
            guard count >= 9 else { return }
            _ = store
            if a.contains("--drawbench") {
                // 自检：把同一帧离屏画 300 次，报告平均每帧花多少 CPU 时间（只量自己的画图代码，不含系统送显）。
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                func cpuNow() -> Double {
                    var u = rusage(); getrusage(RUSAGE_SELF, &u)
                    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
                }
                for _ in 0..<20 { view.cacheDisplay(in: view.bounds, to: rep) }
                let t0 = cpuNow()
                for _ in 0..<300 { view.cacheDisplay(in: view.bounds, to: rep) }
                print(String(format: "画一帧 %.2f 毫秒（%d×%d 像素）", (cpuNow() - t0) / 300 * 1000, rep.pixelsWide, rep.pixelsHigh))
                exit(0)
            }
            let scale: CGFloat = 2
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
        store.interval = 1
    }
}
