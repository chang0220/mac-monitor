import XCTest
@testable import MonitorCore

final class MonitorCoreTests: XCTestCase {
    // MARK: 处理器

    func testCPUUsageSplitsUserAndSystem() {
        // 顺序 [user, system, idle, nice]：这段时间 user 30、system 20、idle 40、nice 10 个滴答。
        let r = CPUMath.usage(prev: [100, 100, 100, 100], cur: [130, 120, 140, 110])
        XCTAssertEqual(r.usage.user, 40, accuracy: 1e-9)      // (30 + 10) / 100
        XCTAssertEqual(r.usage.system, 20, accuracy: 1e-9)
        XCTAssertEqual(r.usage.busy, 60, accuracy: 1e-9)
    }

    func testCPUUsageHandlesCounterWraparound() {
        let r = CPUMath.usage(prev: [UInt32.max - 4, 0, 0, 0], cur: [5, 0, 10, 0])
        XCTAssertEqual(r.usage.user, 50, accuracy: 1e-9)      // user 走了 10，idle 走了 10
    }

    func testCPUUsageNoTicksIsZero() {
        let r = CPUMath.usage(prev: [1, 2, 3, 4], cur: [1, 2, 3, 4])
        XCTAssertEqual(r.usage.busy, 0)
    }

    // MARK: 内存

    func testMemoryBreakdownAddsUpToTotal() {
        let page = 16384.0, total = 1000 * page
        let b = MemoryMath.breakdown(pageSize: page, total: total, internalPages: 400, purgeable: 50,
                                     wired: 150, compressor: 100, external: 200)
        XCTAssertEqual(b.app, 350 * page)
        XCTAssertEqual(b.cached, 250 * page)
        XCTAssertEqual(b.free, 150 * page)
        XCTAssertEqual(b.app + b.wired + b.compressed + b.cached + b.free, total)
    }

    // MARK: 功耗与频率

    func testJoulesUnits() {
        XCTAssertEqual(PowerMath.joules(1500, unit: "mJ"), 1.5)
        XCTAssertEqual(PowerMath.joules(2_000_000, unit: "uJ"), 2)
        XCTAssertEqual(PowerMath.joules(276_241_520, unit: "nJ")!, 0.27624152, accuracy: 1e-12)
        XCTAssertNil(PowerMath.joules(1, unit: "24Mticks"))
    }

    func testFrequencyTableKHzAndHz() {
        // 本机（M4 Pro）能效核表的前两档原始字节：0x000f9060 = 1 020 000 kHz，0x00156c60 = 1 404 000 kHz。
        let m4 = Data([0x60, 0x90, 0x0f, 0x00, 0x16, 0x03, 0, 0, 0x60, 0x6c, 0x15, 0x00, 0x20, 0x03, 0, 0])
        XCTAssertEqual(PowerMath.frequencyTable(m4), [1020, 1404])
        // 老芯片单位是 Hz：600 000 000 Hz = 600 MHz；值为 0 的档位去掉。
        var hz = Data()
        for v in [UInt32(0), 600_000_000] {
            withUnsafeBytes(of: v.littleEndian) { hz.append(contentsOf: $0) }
            hz.append(contentsOf: [0, 0, 0, 0])
        }
        XCTAssertEqual(PowerMath.frequencyTable(hz), [600])
    }

    func testAverageFrequencyIgnoresIdle() {
        let a = PowerMath.averageFrequency(states: [("IDLE", 900), ("V0", 50), ("V1", 50)], table: [1000, 2000])!
        XCTAssertEqual(a.weighted / a.active, 1500)
    }

    func testAverageFrequencyRejectsMismatchedTable() {
        XCTAssertNil(PowerMath.averageFrequency(states: [("IDLE", 1), ("V0", 1)], table: [1000, 2000]))
    }

    // MARK: SMC

    func testSMCDecode() {
        let f = Float(42.5).bitPattern
        let bytes = [UInt8(f & 0xff), UInt8(f >> 8 & 0xff), UInt8(f >> 16 & 0xff), UInt8(f >> 24)]
        XCTAssertEqual(SMCReader.decode(type: SMCReader.typeFlt, size: 4, bytes: bytes), 42.5)
        XCTAssertEqual(SMCReader.decode(type: SMCReader.typeUI8, size: 1, bytes: [2, 0, 0, 0]), 2)
        XCTAssertEqual(SMCReader.decode(type: SMCReader.typeUI16, size: 2, bytes: [0x01, 0x02, 0, 0]), 258)
        XCTAssertNil(SMCReader.decode(type: SMCReader.fourCC("ch8*"), size: 4, bytes: [0, 0, 0, 0]))
    }

    func testChipGeneration() {
        XCTAssertEqual(SMCReader.generation(fromBrand: "Apple M4 Pro"), "M4")
        XCTAssertNil(SMCReader.generation(fromBrand: "Intel(R) Core(TM) i9"))
    }

    // MARK: 网络

    func testNetworkDeltaHandles32BitWrap() {
        XCTAssertEqual(NetworkReader.delta(1500, 1000), 500)
        XCTAssertEqual(NetworkReader.delta(100, UInt64(UInt32.max) - 99), 200)   // 32 位回绕
        XCTAssertEqual(NetworkReader.delta(5, 10_000_000_000), 0)                 // 真 64 位计数变小：接口重置，记 0
    }

    // MARK: 进程

    func testParsePS() {
        let rows = ProcessSampler.parse("""
            1   5:02.11  18432 /sbin/launchd
          812 1-02:03:04.50 204800 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
        bad line
        """)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].name, "launchd")
        XCTAssertEqual(rows[0].cpuSeconds, 302.11, accuracy: 1e-9)
        XCTAssertEqual(rows[1].name, "Google Chrome")
        let expected: Double = 93784.5   // 1 天 2 小时 3 分 4.5 秒
        XCTAssertEqual(rows[1].cpuSeconds, expected, accuracy: 1e-9)
        XCTAssertEqual(rows[1].rssBytes, 204800 * 1024)
    }

    func testRankProcesses() {
        let cur = [ProcessSampler.PSRow(pid: 1, cpuSeconds: 12, rssBytes: 100, name: "a"),
                   ProcessSampler.PSRow(pid: 2, cpuSeconds: 11, rssBytes: 900, name: "b"),
                   ProcessSampler.PSRow(pid: 3, cpuSeconds: 50, rssBytes: 500, name: "new")]
        // pid 3 上次是另一个名字的进程（进程号被重用），不能拿旧的累计时间去减。
        let last: [Int32: (name: String, cpuSeconds: Double)] = [1: ("a", 10), 2: ("b", 10.5), 3: ("old", 1)]
        let s = ProcessSampler.rank(cur: cur, last: last, dt: 2, topCount: 2)
        XCTAssertEqual(s.byCPU.map(\.pid), [1, 2])
        XCTAssertEqual(s.byCPU[0].cpu, 100, accuracy: 1e-9)
        XCTAssertEqual(s.byCPU[1].cpu, 25, accuracy: 1e-9)
        XCTAssertEqual(s.byMemory.map(\.pid), [2, 3])
    }

    // MARK: 文字格式

    func testFormat() {
        XCTAssertEqual(Fmt.bytes(512), "512 B")
        XCTAssertEqual(Fmt.bytes(1500), "1.50 KB")
        XCTAssertEqual(Fmt.bytes(25_769_803_776, binary: true), "24.0 GB")
        XCTAssertEqual(Fmt.bytes(995_000_000_000), "995 GB")
        XCTAssertEqual(Fmt.duration(59), "0 分")
        XCTAssertEqual(Fmt.duration(3 * 3600 + 5 * 60), "3 小时 5 分")
        XCTAssertEqual(Fmt.duration(39 * 86400 + 10 * 3600), "39 天 10 小时")
        XCTAssertEqual(Fmt.frequency(2190), "2.19 GHz")
        // 先算成一个带类型的数再传进去：GitHub 上较旧的编译器对一长串算式会报“无法在合理时间内推断类型”，所以直接写算好的数。
        let seconds: Double = 3_406_991   // 39 天 10 小时 23 分 11 秒 = 39×86400 + 10×3600 + 23×60 + 11
        XCTAssertEqual(Fmt.clock(seconds), "39:10:23:11")
    }

    func testNiceCeiling() {
        XCTAssertEqual(Fmt.niceCeiling(0, floor: 10_000), 10_000)
        XCTAssertEqual(Fmt.niceCeiling(130_000, floor: 10_000), 200_000)
        XCTAssertEqual(Fmt.niceCeiling(6_180_000, floor: 1_000_000), 10_000_000)
    }

    func testRingDropsOldest() {
        var r = Ring(capacity: 3)
        for v in [1.0, 2, 3, 4, 5] { r.push(v) }
        XCTAssertEqual(r.values, [3, 4, 5])
        XCTAssertEqual(r.max, 5)
    }

    // MARK: 真机冒烟（读得到、数值在合理范围）

    func testLiveSampleIsSane() {
        let s = SystemSampler()
        _ = s.sample(detail: false)
        Thread.sleep(forTimeInterval: 0.3)
        let x = s.sample(detail: false)
        let c = try! XCTUnwrap(x.cpu)
        XCTAssertEqual(c.user + c.system + c.idle, 100, accuracy: 0.01)
        XCTAssertEqual(c.cores.count, s.coreKinds.count)
        let m = try! XCTUnwrap(x.memory)
        XCTAssertGreaterThan(m.used, 0)
        XCTAssertLessThanOrEqual(m.used, m.total)
        // 后台模式不读费事的项目。
        XCTAssertNil(x.processes)
        XCTAssertNil(x.power)
        XCTAssertNil(x.battery)
    }

    func testGPUActivePercent() {
        // 4 份时间里 1 份在干活 → 25%；IDLE / OFF 不算干活。
        XCTAssertEqual(GPUMath.activePercent(states: [("OFF", 1), ("IDLE", 2), ("P1", 0.5), ("P2", 0.5)])!, 25, accuracy: 1e-9)
        XCTAssertEqual(GPUMath.activePercent(states: [("IDLE", 3)])!, 0, accuracy: 1e-9)
        XCTAssertNil(GPUMath.activePercent(states: [("IDLE", 0), ("P1", 0)]))
    }

    func testWiFiChannelText() {
        XCTAssertEqual(WiFiMath.channel(number: 100, band: 2, width: 4), "100（5 GHz，160 MHz）")
        XCTAssertEqual(WiFiMath.channel(number: 6, band: 1, width: 1), "6（2.4 GHz，20 MHz）")
        XCTAssertEqual(WiFiMath.channel(number: 37, band: 9, width: 9), "37")   // 不认识的频段 / 频宽不乱写
    }
}
