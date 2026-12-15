import AppKit
import Darwin
import IOKit
import Observation
import SwiftUI

// Tab Hệ thống trên notch: CPU (kèm nhiệt độ chip), RAM, GPU, đĩa, mạng, mỗi thứ một đồ thị 60 giây; app tốn nhất theo
// CPU / bộ nhớ (gộp tiến trình phụ về app chủ), nút X thoát app như ⌘Q.
// Ngoại lệ của "không poll": macOS không báo sự kiện khi tải CPU đổi, nên lấy mẫu mỗi giây, nhưng CHỈ khi có notch đang
// hiện tab này (`show(on:)` / `hide(on:)`); thu notch, đổi tab là dừng hẳn và bỏ lịch sử. Đọc trên một hàng đợi nền.
// Không cần root: Mach (CPU, RAM), IOKit (GPU, đĩa), getifaddrs (mạng), proc_pid_rusage (tiến trình của chính người
// dùng). Nhiệt độ: cảm biến "PMU tdie" qua IOHIDEventSystemClient (API riêng, thiếu thì không hiện).

// MARK: - Hàm thuần (có test)

enum ActivityMath {
    /// % CPU từ hai lần đọc tick [user, system, idle, nice].
    static func cpuPercent(prev: [UInt64]?, now: [UInt64]) -> Double {
        guard let prev, prev.count == 4, now.count == 4 else { return 0 }
        let d = zip(now, prev).map { $0 >= $1 ? $0 - $1 : 0 }
        let total = d.reduce(0, +)
        guard total > 0 else { return 0 }
        return Double(d[0] + d[1] + d[3]) / Double(total) * 100
    }

    /// Phần tăng của bộ đếm 32 bit (if_data quay vòng ở 4 GB).
    static func delta32(prev: UInt64, now: UInt64) -> UInt64 {
        now >= prev ? now - prev : now + (1 << 32) - prev
    }

    /// Byte/giây; bộ đếm lùi (đĩa tháo ra, khởi động lại) thì 0.
    static func rate(prev: UInt64?, now: UInt64, seconds: Double) -> Double {
        guard let prev, now >= prev, seconds > 0 else { return 0 }
        return Double(now - prev) / seconds
    }

    /// Thêm mẫu vào lịch sử, giữ tối đa `limit` mẫu gần nhất.
    static func push(_ a: [Double], _ v: Double, limit: Int) -> [Double] {
        var a = a
        a.append(v)
        if a.count > limit { a.removeFirst(a.count - limit) }
        return a
    }

    /// % CPU của một app (cộng mọi nhân như Activity Monitor) từ thời gian CPU (ns) giữa hai lần đọc.
    static func appCPU(prevNs: UInt64?, nowNs: UInt64, seconds: Double) -> Double {
        guard let prevNs, nowNs >= prevNs, seconds > 0 else { return 0 }
        return Double(nowNs - prevNs) / (seconds * 1e9) * 100
    }

    /// "820 KB/s", "3.0 MB/s".
    static func speed(_ bytesPerSecond: Double) -> String {
        let kb = bytesPerSecond / 1024
        if kb < 1000 { return String(format: "%.0f KB/s", kb) }
        return String(format: "%.1f MB/s", kb / 1024)
    }

    /// "84 MB", "1.2 GB".
    static func bytes(_ b: UInt64) -> String {
        let mb = Double(b) / 1_048_576
        if mb < 1000 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f GB", mb / 1024)
    }

    /// Trần của đồ thị đĩa / mạng: lớn nhất trong lịch sử, ít nhất 1 MB/s để lúc rảnh không phóng to nhiễu.
    static func scale(_ values: [Double]) -> Double {
        max(values.max() ?? 0, 1_048_576)
    }
}

// MARK: - Lấy mẫu (hàng đợi nền)

/// App có giao diện lúc lấy mẫu (chụp trên main).
struct ActivityAppRef: Sendable {
    let pid: pid_t
    let name: String
}

struct ActivitySample: Sendable {
    var cpu: Double
    var memUsed: UInt64
    var memTotal: UInt64
    var gpu: Double?
    var temperature: Double?
    var diskRead: Double
    var diskWrite: Double
    var netIn: Double
    var netOut: Double
    var apps: [ActivityMonitor.App]
}

/// Chỉ dùng trên `ActivityMonitor.queue` (một hàng đợi nối tiếp).
final class ActivitySampler: @unchecked Sendable {
    private let host = mach_host_self()
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(max(tb.denom, 1)))
    }()
    private var last: Date?
    private var prevTicks: [UInt64]?
    private var prevDisk: (read: UInt64, write: UInt64)?
    private var prevNet: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var prevProc: [pid_t: UInt64] = [:]
    private let thermal = ThermalSensors()
    private var sampleCount = 0
    private var temperature: Double?
    /// App chủ của từng tiến trình (tra một lần cho mỗi pid).
    private var owners: [pid_t: pid_t] = [:]

    func sample(apps: [ActivityAppRef]) -> ActivitySample {
        let now = Date()
        let seconds = last.map { now.timeIntervalSince($0) } ?? 0
        last = now
        let ticks = cpuTicks()
        let cpu = ActivityMath.cpuPercent(prev: prevTicks, now: ticks)
        prevTicks = ticks
        let mem = memory()
        let disk = diskBytes()
        let diskRead = ActivityMath.rate(prev: prevDisk?.read, now: disk.read, seconds: seconds)
        let diskWrite = ActivityMath.rate(prev: prevDisk?.write, now: disk.write, seconds: seconds)
        prevDisk = disk
        let (netIn, netOut) = network(seconds: seconds)
        // Nhiệt độ đổi chậm, mỗi lần đọc là vài lần IPC: 5 giây đọc một lần.
        if sampleCount % 5 == 0 || temperature == nil { temperature = thermal.hottestDie() }
        sampleCount += 1
        return ActivitySample(cpu: cpu, memUsed: mem.used, memTotal: mem.total, gpu: gpuUtilization(),
                              temperature: temperature, diskRead: diskRead, diskWrite: diskWrite,
                              netIn: netIn, netOut: netOut, apps: appUsage(apps, seconds: seconds))
    }

    private func cpuTicks() -> [UInt64] {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return prevTicks ?? [0, 0, 0, 0] }
        let t = info.cpu_ticks
        return [UInt64(t.0), UInt64(t.1), UInt64(t.2), UInt64(t.3)]   // user, system, idle, nice
    }

    /// "Bộ nhớ đã dùng" như Activity Monitor: app + wired + nén, không tính cache file và phần có thể xả.
    private func memory() -> (used: UInt64, total: UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        var page: vm_size_t = 0
        guard kr == KERN_SUCCESS, host_page_size(host, &page) == KERN_SUCCESS else { return (0, total) }
        let pages = Int64(vm.active_count) + Int64(vm.inactive_count) + Int64(vm.speculative_count) + Int64(vm.wire_count)
            + Int64(vm.compressor_page_count) - Int64(vm.purgeable_count) - Int64(vm.external_page_count)
        return (UInt64(max(pages, 0)) * UInt64(page), total)
    }

    /// % GPU (Apple Silicon: "Device Utilization %" của IOAccelerator). nil = không đọc được.
    private func gpuUtilization() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while true {
            let e = IOIteratorNext(it)
            guard e != 0 else { break }
            defer { IOObjectRelease(e) }
            guard let stats = IORegistryEntryCreateCFProperty(e, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let u = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, u)
        }
        return best
    }

    private func diskBytes() -> (read: UInt64, write: UInt64) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS else {
            return prevDisk ?? (0, 0)
        }
        defer { IOObjectRelease(it) }
        var read: UInt64 = 0, write: UInt64 = 0
        while true {
            let e = IOIteratorNext(it)
            guard e != 0 else { break }
            defer { IOObjectRelease(e) }
            guard let stats = IORegistryEntryCreateCFProperty(e, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, write)
    }

    /// Wi-Fi / Ethernet (en*), không tính loopback, VPN (utun đếm trùng) hay cầu nối ảo.
    private func network(seconds: Double) -> (rx: Double, tx: Double) {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return (0, 0) }
        defer { freeifaddrs(ifap) }
        var now: [String: (rx: UInt64, tx: UInt64)] = [:]
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let ifa = cur.pointee
            p = ifa.ifa_next
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let data = ifa.ifa_data else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            now[name] = (UInt64(d.ifi_ibytes), UInt64(d.ifi_obytes))
        }
        var rx: UInt64 = 0, tx: UInt64 = 0
        for (name, c) in now {
            guard let prev = prevNet[name] else { continue }
            rx += ActivityMath.delta32(prev: prev.rx, now: c.rx)
            tx += ActivityMath.delta32(prev: prev.tx, now: c.tx)
        }
        prevNet = now
        guard seconds > 0 else { return (0, 0) }
        return (Double(rx) / seconds, Double(tx) / seconds)
    }

    /// CPU và bộ nhớ (footprint, như cột Bộ nhớ của Activity Monitor) của từng app, gộp tiến trình phụ về app chủ.
    private func appUsage(_ apps: [ActivityAppRef], seconds: Double) -> [ActivityMonitor.App] {
        let byPid = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let cap = proc_listallpids(nil, 0)
        guard cap > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(cap) + 64)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var cpu: [pid_t: Double] = [:]
        var mem: [pid_t: UInt64] = [:]
        var nextProc: [pid_t: UInt64] = [:]
        var nextOwners: [pid_t: pid_t] = [:]
        for pid in pids.prefix(Int(max(n, 0))) where pid > 0 {
            var info = rusage_info_v4()
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard r == 0 else { continue }   // tiến trình của user khác (root): không đọc được, bỏ qua
            let ns = (info.ri_user_time + info.ri_system_time) * timebase.numer / timebase.denom
            nextProc[pid] = ns
            let owner = owners[pid] ?? ZAudioResponsible.pid(for: pid)
            nextOwners[pid] = owner
            let app = byPid[owner] != nil ? owner : (byPid[pid] != nil ? pid : nil)
            guard let app else { continue }
            cpu[app, default: 0] += ActivityMath.appCPU(prevNs: prevProc[pid], nowNs: ns, seconds: seconds)
            mem[app, default: 0] += info.ri_phys_footprint
        }
        prevProc = nextProc
        owners = nextOwners
        return mem.keys.compactMap { pid in
            byPid[pid].map { ActivityMonitor.App(id: pid, name: $0.name, cpu: cpu[pid] ?? 0, memory: mem[pid] ?? 0) }
        }
    }
}

/// Cảm biến nhiệt "PMU tdie*" (nhân chip) qua IOHIDEventSystemClient. Tạo khi bắt đầu lấy mẫu, bỏ khi dừng.
final class ThermalSensors {
    private var client: AnyObject?
    private var services: [AnyObject] = []

    init() {
        guard let create = PrivateAPI.hidClientCreate, let setMatching = PrivateAPI.hidClientSetMatching,
              let copyServices = PrivateAPI.hidClientCopyServices, let copyProperty = PrivateAPI.hidServiceCopyProperty,
              let c = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Cảm biến nhiệt độ: trang usage 0xff00, usage 5.
        _ = setMatching(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let all = copyServices(c)?.takeRetainedValue() as? [AnyObject] ?? []
        let dies = all.compactMap { s -> (String, AnyObject)? in
            let name = copyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            return name.hasPrefix("PMU") && name.contains("tdie") ? (name, s) : nil
        }
        .sorted { $0.0 < $1.0 }
        // Mỗi cảm biến một lần IPC: lấy 4 cái rải đều là đủ thấy chip nóng tới đâu.
        let step = max(dies.count / 4, 1)
        services = stride(from: 0, to: dies.count, by: step).prefix(4).map { dies[$0].1 }
        client = c
    }

    /// °C của cảm biến nóng nhất; nil = không có cảm biến / API.
    func hottestDie() -> Double? {
        guard client != nil, let copyEvent = PrivateAPI.hidServiceCopyEvent, let getFloat = PrivateAPI.hidEventGetFloat else { return nil }
        var best: Double?
        for s in services {
            guard let e = copyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }   // 15 = kIOHIDEventTypeTemperature
            let v = getFloat(e, 15 << 16)
            if v > 0 && v < 150 { best = max(best ?? 0, v) }
        }
        return best
    }
}

extension PrivateAPI {
    static let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    typealias HIDClientCreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias HIDClientSetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    typealias HIDClientCopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias HIDServiceCopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    typealias HIDServiceCopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias HIDEventGetFloatFn = @convention(c) (AnyObject, Int32) -> Double
    static let hidClientCreate = sym(ioKit, "IOHIDEventSystemClientCreate", HIDClientCreateFn.self)
    static let hidClientSetMatching = sym(ioKit, "IOHIDEventSystemClientSetMatching", HIDClientSetMatchingFn.self)
    static let hidClientCopyServices = sym(ioKit, "IOHIDEventSystemClientCopyServices", HIDClientCopyServicesFn.self)
    static let hidServiceCopyProperty = sym(ioKit, "IOHIDServiceClientCopyProperty", HIDServiceCopyPropertyFn.self)
    static let hidServiceCopyEvent = sym(ioKit, "IOHIDServiceClientCopyEvent", HIDServiceCopyEventFn.self)
    static let hidEventGetFloat = sym(ioKit, "IOHIDEventGetFloatValue", HIDEventGetFloatFn.self)
}

// MARK: - Trạng thái (main)

@MainActor @Observable
final class ActivityMonitor {
    enum Sort: String { case cpu, memory }

    struct App: Identifiable, Equatable, Sendable {
        let id: pid_t
        let name: String
        let cpu: Double
        let memory: UInt64
    }

    static let historyLength = 60
    nonisolated static let queue = DispatchQueue(label: "com.zmac.activity", qos: .utility)

    private(set) var cpu: [Double] = []
    private(set) var ram: [Double] = []
    private(set) var gpu: [Double] = []
    private(set) var disk: [Double] = []
    private(set) var net: [Double] = []
    private(set) var latest: ActivitySample?
    private(set) var apps: [App] = []
    var sort = Sort(rawValue: Pref.string("activity.sort", "cpu")) ?? .cpu {
        didSet {
            Pref.set("activity.sort", sort.rawValue)
            apps = Self.sorted(apps, by: sort)
        }
    }

    @ObservationIgnored private var viewers = Set<ObjectIdentifier>()
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var sampler: ActivitySampler?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var icons: [pid_t: NSImage] = [:]
    #if DEBUG
    @ObservationIgnored private var previewing = false
    #endif

    // MARK: Vòng đời: chỉ lấy mẫu khi có notch đang hiện tab

    func show(on viewer: AnyObject) {
        let first = viewers.isEmpty
        viewers.insert(ObjectIdentifier(viewer))
        guard first else { return }
        #if DEBUG
        if previewing { return }
        #endif
        sampler = ActivitySampler()
        tick()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        t.resume()
        timer = t
    }

    func hide(on viewer: AnyObject) {
        guard viewers.remove(ObjectIdentifier(viewer)) != nil, viewers.isEmpty else { return }
        stop()
    }

    func hideAll() {
        viewers.removeAll()
        stop()
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        sampler = nil
        busy = false
        #if DEBUG
        if previewing { return }
        #endif
        cpu = []; ram = []; gpu = []; disk = []; net = []
        latest = nil
        apps = []
        icons = [:]
    }

    private func tick() {
        guard !busy, let sampler else { return }
        busy = true
        let own = getpid()
        let refs = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .map { ActivityAppRef(pid: $0.processIdentifier, name: $0.localizedName ?? $0.bundleIdentifier ?? "?") }
        Self.queue.async {
            let s = sampler.sample(apps: refs)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.sampler === sampler else { return }
                    self.busy = false
                    self.apply(s)
                }
            }
        }
    }

    private func apply(_ s: ActivitySample) {
        let n = Self.historyLength
        cpu = ActivityMath.push(cpu, s.cpu, limit: n)
        ram = ActivityMath.push(ram, s.memTotal > 0 ? Double(s.memUsed) / Double(s.memTotal) * 100 : 0, limit: n)
        if let g = s.gpu { gpu = ActivityMath.push(gpu, g, limit: n) }
        disk = ActivityMath.push(disk, s.diskRead + s.diskWrite, limit: n)
        net = ActivityMath.push(net, s.netIn + s.netOut, limit: n)
        latest = s
        apps = Self.sorted(s.apps, by: sort)
    }

    static func sorted(_ apps: [App], by sort: Sort) -> [App] {
        apps.sorted { a, b in
            switch sort {
            case .cpu: a.cpu != b.cpu ? a.cpu > b.cpu : a.memory > b.memory
            case .memory: a.memory > b.memory
            }
        }
    }

    // MARK: Thao tác

    func icon(_ app: App) -> NSImage? {
        if let i = icons[app.id] { return i }
        let i = NSRunningApplication(processIdentifier: app.id)?.icon
        icons[app.id] = i
        return i
    }

    /// Thoát như ⌘Q: app còn tài liệu chưa lưu thì tự hỏi.
    func quit(_ app: App) {
        NSRunningApplication(processIdentifier: app.id)?.terminate()
    }

    static func openActivityMonitor() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Chẩn đoán

    /// `--diagnose`: hai lần lấy mẫu cách nhau 1 giây.
    static func diagnose() {
        let s = ActivitySampler()
        let refs = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .map { ActivityAppRef(pid: $0.processIdentifier, name: $0.localizedName ?? "?") }
        _ = s.sample(apps: refs)
        Thread.sleep(forTimeInterval: 1)
        let t0 = Date()
        let r = s.sample(apps: refs)
        let ms = Date().timeIntervalSince(t0) * 1000
        print("  tab Hệ thống (một lần lấy mẫu: \(String(format: "%.1f", ms)) ms, mỗi giây khi tab mở):")
        print(String(format: "    CPU %.0f%%, RAM %@ / %@, GPU %@, nhiệt độ chip %@",
                     r.cpu, ActivityMath.bytes(r.memUsed), ActivityMath.bytes(r.memTotal),
                     r.gpu.map { String(format: "%.0f%%", $0) } ?? "không đọc được",
                     r.temperature.map { String(format: "%.0f°C", $0) } ?? "không đọc được"))
        print("    đĩa đọc \(ActivityMath.speed(r.diskRead)), ghi \(ActivityMath.speed(r.diskWrite)); "
              + "mạng nhận \(ActivityMath.speed(r.netIn)), gửi \(ActivityMath.speed(r.netOut))")
        for a in sorted(r.apps, by: .memory).prefix(3) {
            print(String(format: "    %@: CPU %.1f%%, %@", a.name, a.cpu, ActivityMath.bytes(a.memory)))
        }
    }

    #if DEBUG
    /// Chỉ `--render-ui`: số liệu mẫu.
    func previewSample() {
        previewing = true
        func wave(_ base: Double, _ amp: Double) -> [Double] {
            (0..<Self.historyLength).map { i -> Double in
                let x = Double(i)
                let a: Double = sin(x / 3)
                let b: Double = sin(x * 1.7)
                return base + amp * a + amp * 0.4 * b
            }
        }
        cpu = wave(23, 8)
        ram = wave(45, 1)
        gpu = wave(17, 6)
        disk = wave(2_400_000, 1_500_000)
        net = wave(1_800_000, 1_200_000)
        latest = ActivitySample(cpu: 23, memUsed: 7_700_000_000, memTotal: 17_179_869_184, gpu: 17, temperature: 51,
                                diskRead: 2_100_000, diskWrite: 1_000_000, netIn: 1_700_000, netOut: 400_000, apps: [])
        apps = Self.sorted([
            App(id: 1, name: "Brave Browser", cpu: 6.2, memory: 1_290_000_000),
            App(id: 2, name: "Visual Studio Code", cpu: 3.8, memory: 954_000_000),
            App(id: 3, name: "Spotify", cpu: 0.9, memory: 325_000_000),
            App(id: 4, name: "Mail", cpu: 0.4, memory: 230_000_000),
            App(id: 5, name: "Notes", cpu: 0.1, memory: 88_000_000),
        ], by: sort)
    }
    #endif
}

// MARK: - Giao diện

struct NotchActivityView: View {
    let model: NotchSurface
    let monitor: ActivityMonitor

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                let s = monitor.latest
                ActivityCard(title: "CPU", value: s.map { Self.percent($0.cpu) } ?? "–",
                             extra: s?.temperature.map { String(format: "%.0f°", $0) },
                             values: monitor.cpu, maxValue: 100, color: ZTheme.blue.light,
                             help: L("Tải CPU, kèm nhiệt độ chip", "CPU load, with chip temperature"))
                ActivityCard(title: "RAM", value: monitor.ram.last.map(Self.percent) ?? "–", extra: nil,
                             values: monitor.ram, maxValue: 100, color: ZTheme.purple.light,
                             help: s.map { "\(ActivityMath.bytes($0.memUsed)) / \(ActivityMath.bytes($0.memTotal))" } ?? "")
                ActivityCard(title: "GPU", value: monitor.gpu.last.map(Self.percent) ?? "–", extra: nil,
                             values: monitor.gpu, maxValue: 100, color: ZTheme.green.light, help: "GPU")
                ActivityCard(title: L("ĐĨA", "DISK"), value: s.map { ActivityMath.speed($0.diskRead + $0.diskWrite) } ?? "–", extra: nil,
                             values: monitor.disk, maxValue: ActivityMath.scale(monitor.disk), color: Color(hex: 0xFFC94D),
                             help: s.map { L("Đọc \(ActivityMath.speed($0.diskRead)) · ghi \(ActivityMath.speed($0.diskWrite))",
                                             "Read \(ActivityMath.speed($0.diskRead)) · write \(ActivityMath.speed($0.diskWrite))") } ?? "")
                ActivityCard(title: L("MẠNG", "NET"), value: s.map { ActivityMath.speed($0.netIn + $0.netOut) } ?? "–", extra: nil,
                             values: monitor.net, maxValue: ActivityMath.scale(monitor.net), color: ZTheme.blue.dark,
                             help: s.map { L("Nhận \(ActivityMath.speed($0.netIn)) · gửi \(ActivityMath.speed($0.netOut))",
                                             "Down \(ActivityMath.speed($0.netIn)) · up \(ActivityMath.speed($0.netOut))") } ?? "")
            }
            appList
        }
        .onAppear { monitor.show(on: model) }
        .onDisappear { monitor.hide(on: model) }
    }

    private static func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }

    private var appList: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(L("Ứng dụng", "Apps")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
                sortButton(.cpu, "CPU").frame(width: 52, alignment: .trailing)
                sortButton(.memory, L("Bộ nhớ", "Memory")).frame(width: 66, alignment: .trailing)
                Button { ActivityMonitor.openActivityMonitor() } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Mở Activity Monitor", "Open Activity Monitor"))
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 1) {
                    ForEach(monitor.apps.prefix(15)) { app in row(app) }
                }
                .padding(.bottom, 6)
            }
            // Còn app ở dưới: mờ dần mép dưới thay vì cắt ngang dòng.
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.85),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func sortButton(_ s: ActivityMonitor.Sort, _ title: String) -> some View {
        let on = monitor.sort == s
        return Button { monitor.sort = s } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(on ? Color.black.opacity(0.85) : .white.opacity(0.55))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(on ? ZTheme.blue.light : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L("Sắp theo \(title)", "Sort by \(title)"))
    }

    private func row(_ app: ActivityMonitor.App) -> some View {
        HStack(spacing: 8) {
            Group {
                if let icon = monitor.icon(app) {
                    Image(nsImage: icon).resizable()
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.15))
                }
            }
            .frame(width: 16, height: 16)
            Text(app.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 0)
            Text(String(format: "%.1f%%", app.cpu))
                .font(.system(size: 11.5, weight: monitor.sort == .cpu ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(monitor.sort == .cpu ? 0.9 : 0.55))
                .frame(width: 52, alignment: .trailing)
            Text(ActivityMath.bytes(app.memory))
                .font(.system(size: 11.5, weight: monitor.sort == .memory ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(monitor.sort == .memory ? 0.9 : 0.55))
                .frame(width: 66, alignment: .trailing)
            QuitButton { monitor.quit(app) }
                .help(L("Thoát \(app.name) (như ⌘Q)", "Quit \(app.name) (like ⌘Q)"))
        }
        .frame(height: 20)
    }
}

private struct QuitButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(hover ? 0.95 : 0.5))
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(hover ? 0.18 : 0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Một chỉ số: tên, giá trị hiện tại, đồ thị 60 giây.
private struct ActivityCard: View {
    let title: String
    let value: String
    let extra: String?
    let values: [Double]
    let maxValue: Double
    let color: Color
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                Spacer(minLength: 2)
                Text(value).font(.system(size: 11.5, weight: .bold).monospacedDigit()).lineLimit(1)
                if let extra {
                    Text(extra).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
            }
            Sparkline(values: values, maxValue: maxValue, color: color).frame(height: 22)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(0.07)))
        .help(help)
    }
}

/// Đồ thị đường: mẫu mới nhất ở mép phải, chấm ở cuối. Vẽ lại mỗi giây khi có mẫu mới (chỉ lúc tab hiện).
private struct Sparkline: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        GeometryReader { g in
            let pts = points(g.size)
            ZStack(alignment: .topLeading) {
                Path { p in p.addLines(pts) }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                if let last = pts.last {
                    Circle().fill(color).frame(width: 4.5, height: 4.5).position(last)
                }
            }
        }
    }

    private func points(_ size: CGSize) -> [CGPoint] {
        guard values.count > 1, maxValue > 0 else { return [] }
        let step = size.width / CGFloat(ActivityMonitor.historyLength - 1)
        let start = size.width - step * CGFloat(values.count - 1)
        return values.enumerated().map { i, v in
            let y = size.height - 2 - CGFloat(min(max(v / maxValue, 0), 1)) * (size.height - 4)
            return CGPoint(x: start + CGFloat(i) * step, y: y)
        }
    }
}
