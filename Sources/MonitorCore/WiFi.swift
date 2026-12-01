import Foundation
import CoreWLAN

/// 当前 Wi‑Fi 连接的参数。没连 Wi‑Fi（或机器没有无线网卡）时整个读数是 nil。
public struct WiFiReading: Sendable, Equatable {
    public var interface: String        // 例如 en0
    public var phyMode: String?         // 例如 802.11ax
    public var channel: String?         // 例如 100（5 GHz，160 MHz）
    public var rssi: Int?               // 信号强度，dBm（负数，越接近 0 越强）
    public var noise: Int?              // 噪声，dBm
    public var transmitRate: Double?    // 当前协商的发送速率，Mbps
}

public enum WiFiMath {
    /// 信道写法：信道号（频段，频宽）。band：1 = 2.4 GHz，2 = 5 GHz，3 = 6 GHz；width：1–4 = 20 / 40 / 80 / 160 MHz
    /// （CoreWLAN 的 CWChannelBand / CWChannelWidth 的取值）。不认识的值就不写那一段。
    public static func channel(number: Int, band: Int, width: Int) -> String {
        let b = [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][band]
        let w = [1: "20 MHz", 2: "40 MHz", 3: "80 MHz", 4: "160 MHz"][width]
        let parts = [b, w].compactMap { $0 }
        return parts.isEmpty ? "\(number)" : "\(number)（\(parts.joined(separator: "，"))）"
    }
}

/// 读系统的 CoreWLAN（苹果公开的无线网卡接口；按住 Option 点菜单栏 Wi‑Fi 图标看到的就是这些数）。
/// 不读网络名：读网络名要“定位”权限，为这一项去要权限不值得。
public enum WiFiReader {
    public static func read() -> WiFiReading? {
        guard let i = CWWiFiClient.shared().interface(), let name = i.interfaceName, i.powerOn() else { return nil }
        let phy: String?
        switch i.activePHYMode() {
        case .mode11a: phy = "802.11a"
        case .mode11b: phy = "802.11b"
        case .mode11g: phy = "802.11g"
        case .mode11n: phy = "802.11n"
        case .mode11ac: phy = "802.11ac"
        case .mode11ax: phy = "802.11ax"
        case .modeNone: return nil          // 开着但没连上
        @unknown default: phy = nil         // 更新的协议：系统给了这里不认识的值，不乱写
        }
        var r = WiFiReading(interface: name, phyMode: phy)
        if let c = i.wlanChannel() {
            r.channel = WiFiMath.channel(number: c.channelNumber, band: c.channelBand.rawValue, width: c.channelWidth.rawValue)
        }
        let rssi = i.rssiValue(), noise = i.noiseMeasurement(), rate = i.transmitRate()
        if rssi != 0 { r.rssi = rssi }
        if noise != 0 { r.noise = noise }
        if rate > 0 { r.transmitRate = rate }
        return r
    }
}
