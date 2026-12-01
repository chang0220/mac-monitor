import AppKit

enum Theme {
    static func dyn(_ dark: UInt32, _ light: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? hex(dark) : hex(light)
        }
    }

    static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255,
                blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    // 配色对照 Windows 11 任务管理器（浅色 / 深色跟随系统）：
    // 外层是窗口底色，内容区是一块略亮的“卡片”；每类设备的图一种颜色（CPU 蓝、内存紫、磁盘绿、网络棕橙）。
    // 外壳和进程页对过真实截图（维基百科 Windows_Task_Manager_screenshot.png）；具体色值是照着截图取的近似值。
    // 电源、传感器是 Mac 才有的页，颜色是按同一套路另选的。
    static let bg = dyn(0x202020, 0xf3f3f3)        // 窗口底色（左侧图标栏）
    static let card = dyn(0x272727, 0xf9f9f9)      // 内容区
    static let line = dyn(0x383838, 0xe5e5e5)
    static let track = dyn(0x343434, 0xe9e9e9)
    static let text = dyn(0xffffff, 0x1b1b1b)
    static let muted = dyn(0xababab, 0x5f5f5f)
    static let dim = dyn(0x5c5c5c, 0xc4c4c4)
    static let sel = dyn(0x343434, 0xeaeaea)
    static let pill = dyn(0x60cdff, 0x005fb8)      // 选中项左边的小竖条、表格里的强调色
    static let cpu = dyn(0x4aa8e0, 0x117dbb)
    static let memory = dyn(0xb86ad6, 0x8b12ae)
    static let gpu = dyn(0x4aa8e0, 0x117dbb)
    static let disk = dyn(0x74c043, 0x4da60c)
    static let network = dyn(0xd98236, 0xa74f01)
    static let power = dyn(0x2bb5a3, 0x008272)
    static let sensor = dyn(0xef6a5e, 0xc42b1c)
}

enum Fonts {
    static let model = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let label = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let big = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .medium)
    static let mid = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .medium)
    static let title = NSFont.systemFont(ofSize: 24, weight: .regular)
    static let pageName = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let colTotal = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .regular)
    static let value = NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .regular)
    static let item = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let tab = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let head = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let body = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let small = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
}
