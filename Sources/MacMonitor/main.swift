import AppKit
import MonitorCore

let args = CommandLine.arguments
if args.contains("--dump") {
    Dump.run(channels: false)
    exit(0)
}
// 自检：显卡利用率的两种读法并排打印（按时长统计的占比 / 驱动公布的瞬时值），以及每次读取耗时。
if args.contains("--gpucheck") {
    let r = GPUActivityReader()
    _ = r.read()
    for _ in 0..<8 {
        Thread.sleep(forTimeInterval: 1)
        let t0 = DispatchTime.now().uptimeNanoseconds
        let v = r.read()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        print(String(format: "按时长 %@  驱动瞬时值 %.0f%%  读取耗时 %.2f 毫秒", v.map { String(format: "%.1f%%", $0) } ?? "—", GPUReader.read()?.utilization ?? -1, ms))
    }
    exit(0)
}
// 自检：读一次 Wi‑Fi 连接参数并计时。
if args.contains("--wificheck") {
    for _ in 0..<3 {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let w = WiFiReader.read()
        print(String(format: "%.2f 毫秒", Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6), w.map { "\($0)" } ?? "没有 Wi‑Fi 连接")
    }
    exit(0)
}
if args.contains("--bench") {
    Dump.bench()
    exit(0)
}
if let i = args.firstIndex(of: "--status-preview"), i + 1 < args.count {
    StatusImage.writePreview(to: args[i + 1])
    exit(0)
}
if args.contains("--channels") {
    Dump.run(channels: true)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()

if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    // 自检：把界面渲染成图片后退出，不出现在程序坞里。
    app.setActivationPolicy(.prohibited)
    delegate.renderSnapshot(to: args[i + 1], dark: !args.contains("--light"))
    app.run()
} else {
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
