import AppKit
import CoreAudio
import CoreBluetooth
import CoreWLAN
import Observation
import SwiftUI
import ZMacShared

// Tab Điều khiển trên notch: âm lượng và loa, độ sáng màn đang xem, pin, các ô bật / tắt nhanh (Wi-Fi, Bluetooth,
// micro, Night Shift, chế độ tối, giữ máy thức).
// Không làm gì khi tab không hiện: trạng thái đọc lúc tab hiện ra; listener Core Audio và thông báo đổi giao diện chỉ
// sống khi có notch đang hiện tab này (`show(on:)` / `hide(on:)`). Wi-Fi, Bluetooth, Night Shift chỉ đọc lúc mở tab
// và sau mỗi lần bấm.
// Bluetooth, Night Shift, chế độ tối là API riêng (`PrivateAPI`): thiếu thì ô đó ẩn. Bluetooth chỉ gọi khi đã có quyền
// Bluetooth (như module Pin thiết bị); chưa có thì ô mờ, bấm để hỏi quyền.

/// Màn chỉnh được độ sáng.
struct BrightnessTarget: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
}

@MainActor @Observable
final class QuickControls {
    enum Page { case main, outputs, displays, wifi, bluetooth }

    private typealias Listener = (object: AudioObjectID, address: AudioObjectPropertyAddress,
                                  block: AudioObjectPropertyListenerBlock)

    /// Trang chọn loa / màn, danh sách Wi-Fi / Bluetooth thay cho bảng chính (menu thả xuống sẽ làm notch tưởng chuột đã
    /// ra ngoài mà thu lại). Đổi bằng `go(_:)`.
    private(set) var page: Page = .main
    /// Chỉ có khi đang mở trang tương ứng.
    private(set) var wifiPage: WiFiPage?
    private(set) var bluetoothPage: BluetoothPage?
    private(set) var outputs: [ZAudioDevice] = []
    private(set) var outputID = AudioDeviceID(0)
    private(set) var volume: Double = 0
    private(set) var muted = false
    /// Loa có âm lượng phần cứng (TV qua HDMI thường không có).
    private(set) var volumeSettable = false
    private(set) var muteSettable = false
    /// Micro đang thu (không tắt tiếng). nil = không có micro, hoặc micro không có nút tắt tiếng.
    private(set) var micLive: Bool?
    /// nil = máy không có / API không còn: ẩn ô.
    private(set) var wifi: Bool?
    /// Tên mạng đang dùng; nil khi chưa có quyền Vị trí (macOS giấu tên) hoặc chưa vào mạng nào.
    private(set) var currentSSID: String?
    private(set) var bluetooth: Bool?
    /// Chưa có quyền Bluetooth: ô vẫn hiện (mờ), bấm để hỏi quyền.
    private(set) var bluetoothNeedsPermission = false
    private(set) var nightShift: Bool?
    private(set) var darkMode: Bool?
    private(set) var displays: [BrightnessTarget] = []
    private(set) var brightness: [CGDirectDisplayID: Double] = [:]
    /// Màn người dùng chọn trong trang chọn màn; nil = màn của notch đang mở.
    var displayChoice: CGDirectDisplayID?

    @ObservationIgnored private var viewers = Set<ObjectIdentifier>()
    @ObservationIgnored private var listeners: [Listener] = []
    @ObservationIgnored private var levelListeners: [Listener] = []
    @ObservationIgnored private var inputID = AudioDeviceID(0)
    @ObservationIgnored private var themeObserver: NSObjectProtocol?
    @ObservationIgnored private var wifiBusy = false
    @ObservationIgnored private var bluetoothPermission: BluetoothPermission?
    #if DEBUG
    @ObservationIgnored private var previewing = false
    #endif

    // MARK: Vòng đời

    /// Một notch bắt đầu hiện tab này: notch đầu tiên thì đọc trạng thái và bắt đầu nghe.
    func show(on viewer: AnyObject) {
        let first = viewers.isEmpty
        viewers.insert(ObjectIdentifier(viewer))
        guard first else { return }
        #if DEBUG
        if previewing { return }
        #endif
        startWatching()
        readDevices()
        readDisplays()
        readToggles()
    }

    /// Notch thôi hiện tab này (đổi tab, thu lại, đóng). Không còn notch nào thì gỡ hết.
    func hide(on viewer: AnyObject) {
        guard viewers.remove(ObjectIdentifier(viewer)) != nil, viewers.isEmpty else { return }
        stopWatching()
    }

    func hideAll() {
        viewers.removeAll()
        stopWatching()
    }

    private func startWatching() {
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                    kAudioHardwarePropertyDefaultInputDevice] {
            if let l = listen(ZAudioHAL.system, ZAudioHAL.addr(sel), { [weak self] in self?.readDevices() }) {
                listeners.append(l)
            }
        }
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.darkMode = PrivateAPI.getDarkTheme?() }
        }
    }

    private func stopWatching() {
        for l in listeners + levelListeners { unlisten(l) }
        listeners = []
        levelListeners = []
        if let themeObserver { DistributedNotificationCenter.default().removeObserver(themeObserver) }
        themeObserver = nil
        go(.main)
        displayChoice = nil
    }

    /// Mở trang (Wi-Fi, Bluetooth tạo model riêng lúc mở, bỏ lúc rời trang).
    func go(_ p: Page) {
        guard p != page else { return }
        wifiPage?.close()
        wifiPage = nil
        bluetoothPage?.close()
        bluetoothPage = nil
        page = p
        #if DEBUG
        if previewing {
            if p == .wifi { wifiPage = WiFiPage.preview(controls: self) }
            if p == .bluetooth { bluetoothPage = BluetoothPage.preview() }
            return
        }
        #endif
        switch p {
        case .wifi:
            let w = WiFiPage(controls: self)
            wifiPage = w
            w.open()
        case .bluetooth:
            let b = BluetoothPage()
            bluetoothPage = b
            b.open()
        default:
            break
        }
    }

    private func listen(_ obj: AudioObjectID, _ address: AudioObjectPropertyAddress,
                        _ action: @escaping @MainActor () -> Void) -> Listener? {
        var a = address
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { action() } }
        guard AudioObjectAddPropertyListenerBlock(obj, &a, .main, block) == noErr else { return nil }
        return (obj, address, block)
    }

    private func unlisten(_ l: Listener) {
        var a = l.address
        AudioObjectRemovePropertyListenerBlock(l.object, &a, .main, l.block)
    }

    // MARK: Âm thanh

    private func readDevices() {
        let outs = ZAudioHAL.devices().filter { ZAudioHAL.hasStreams($0.id, output: true) }
        if outs != outputs { outputs = outs }
        let out = ZAudioHAL.defaultDevice(output: true)
        let inp = ZAudioHAL.defaultDevice(output: false)
        if out != outputID || inp != inputID || levelListeners.isEmpty {
            outputID = out
            inputID = inp
            // Nghe âm lượng / tắt tiếng của đúng loa và micro đang dùng (phím âm lượng, app khác chỉnh).
            levelListeners.forEach(unlisten)
            levelListeners = []
            var watch = out != 0 ? ZAudioHAL.volumeWatchAddresses(output: true).map { (out, $0) } : []
            if inp != 0 { watch.append((inp, ZAudioHAL.addr(kAudioDevicePropertyMute, ZAudioHAL.scope(output: false)))) }
            for (device, a) in watch {
                if let l = listen(device, a, { [weak self] in self?.readLevels() }) { levelListeners.append(l) }
            }
        }
        readLevels()
    }

    private func readLevels() {
        volumeSettable = ZAudioHAL.canSetVolume(outputID, output: true)
        muteSettable = ZAudioHAL.hasMute(outputID, output: true)
        volume = Double(ZAudioHAL.volume(outputID, output: true) ?? 0)
        muted = ZAudioHAL.isMuted(outputID, output: true)
        micLive = inputID != 0 && ZAudioHAL.hasMute(inputID, output: false) ? !ZAudioHAL.isMuted(inputID, output: false) : nil
    }

    var outputName: String {
        outputs.first { $0.id == outputID }?.name ?? L("Không có loa", "No output")
    }

    func setVolume(_ v: Double) {
        let v = min(max(v, 0), 1)
        volume = v
        ZAudioHAL.setVolume(outputID, output: true, Float(v))
        // Như phím âm lượng: kéo lên thì bỏ tắt tiếng.
        if muted && v > 0 {
            ZAudioHAL.setMuted(outputID, output: true, false)
            muted = false
        }
    }

    func toggleMute() {
        guard muteSettable else { return }
        ZAudioHAL.setMuted(outputID, output: true, !muted)
        muted.toggle()
    }

    func selectOutput(_ id: AudioDeviceID) {
        ZAudioHAL.setDefaultDevice(id, output: true)
        go(.main)
        readDevices()
    }

    func toggleMic() {
        guard let live = micLive else { return }
        ZAudioHAL.setMuted(inputID, output: false, live)
        micLive = !live
    }

    // MARK: Độ sáng

    /// Màn tích hợp qua DisplayServices; màn ngoài chỉ khi module Màn hình chạy (DDC, hoặc làm tối bằng phần mềm).
    private func readDisplays() {
        var list: [BrightnessTarget] = []
        var values: [CGDirectDisplayID: Double] = [:]
        if let dm = ModuleManager.shared.module(DisplayModule.self) {
            for d in dm.displays where [.native, .ddc, .software].contains(d.method) {
                list.append(BrightnessTarget(id: d.id, name: d.name))
                values[d.id] = d.method == .native ? (DisplayModule.nativeBrightness(d.id) ?? d.brightness) : d.brightness
            }
        } else if PrivateAPI.setBrightness != nil {
            for s in NSScreen.screens where CGDisplayIsBuiltin(s.displayID) != 0 {
                guard let b = DisplayModule.nativeBrightness(s.displayID) else { continue }
                list.append(BrightnessTarget(id: s.displayID, name: s.localizedName))
                values[s.displayID] = b
            }
        }
        displays = list
        brightness = values
    }

    /// Màn đang chỉnh: màn người dùng chọn, không thì màn của notch (`own`), không thì màn đầu tiên.
    func target(own: CGDirectDisplayID?) -> BrightnessTarget? {
        displays.first { $0.id == (displayChoice ?? own) } ?? displays.first
    }

    func setBrightness(_ id: CGDirectDisplayID, _ v: Double) {
        let v = min(max(v, 0), 1)
        brightness[id] = v
        if let dm = ModuleManager.shared.module(DisplayModule.self), dm.displays.contains(where: { $0.id == id }) {
            dm.setBrightness(id, v)
        } else {
            _ = PrivateAPI.setBrightness?(id, Float(v))
        }
    }

    func selectDisplay(_ id: CGDirectDisplayID) {
        displayChoice = id
        go(.main)
    }

    // MARK: Ô bật / tắt

    private func readToggles() {
        let iface = CWWiFiClient().interface()
        wifi = iface?.powerOn()
        currentSSID = iface?.ssid()
        readBluetooth()
        nightShift = PrivateAPI.nightShift()
        darkMode = PrivateAPI.setDarkTheme != nil ? PrivateAPI.getDarkTheme?() : nil
    }

    /// Bật / tắt Wi-Fi mất một lúc: làm trên luồng nền, ô đổi màu ngay.
    func toggleWiFi() {
        guard let on = wifi, !wifiBusy else { return }
        wifiBusy = true
        wifi = !on
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let iface = CWWiFiClient().interface()
            try? iface?.setPower(!on)
            let now = iface?.powerOn()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.wifiBusy = false
                    self.wifi = now
                    if now == true { self.wifiPage?.scan() } else { self.currentSSID = nil }
                }
            }
        }
    }

    private func readBluetooth() {
        let allowed = CBManager.authorization == .allowedAlways
        bluetooth = allowed ? PrivateAPI.bluetoothPower.map { $0() != 0 } : nil
        bluetoothNeedsPermission = !allowed && PrivateAPI.setBluetoothPower != nil
    }

    /// Chưa hỏi thì macOS hiện hộp hỏi quyền; đã từ chối thì mở trang Quyền riêng tư → Bluetooth.
    func requestBluetooth() {
        guard CBManager.authorization == .notDetermined else {
            Self.openSystemSettings("com.apple.preference.security?Privacy_Bluetooth")
            return
        }
        let p = BluetoothPermission()
        bluetoothPermission = p
        p.request { [weak self] _ in
            self?.bluetoothPermission = nil
            self?.readBluetooth()
        }
    }

    func toggleBluetooth() {
        guard let on = bluetooth, let set = PrivateAPI.setBluetoothPower else { return }
        set(on ? 0 : 1)
        // bluetoothd đổi trạng thái sau một lúc: không đọc lại ngay. Đang mở danh sách thì đọc lại thiết bị sau 2 s
        // (thiết bị tự nối lại cũng báo qua thông báo kết nối).
        bluetooth = !on
        guard !on, bluetoothPage != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.bluetoothPage?.reload() }
        }
    }

    func setCurrentSSID(_ ssid: String?) {
        if currentSSID != ssid { currentSSID = ssid }
    }

    func toggleNightShift() {
        guard let on = nightShift else { return }
        nightShift = PrivateAPI.setNightShift(!on) ? !on : PrivateAPI.nightShift()
    }

    func toggleDarkMode() {
        guard let on = darkMode, let set = PrivateAPI.setDarkTheme else { return }
        set(!on)
        darkMode = !on
    }

    static func openSystemSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }

    /// `--diagnose`: đọc trạng thái các ô của tab Điều khiển, không đổi gì.
    static func diagnose() {
        func state(_ b: Bool?) -> String { b.map { $0 ? "bật" : "tắt" } ?? "không có" }
        print("  tab Điều khiển:")
        let bt = CBManager.authorization == .allowedAlways ? state(PrivateAPI.bluetoothPower.map { $0() != 0 }) : "chưa có quyền"
        print("    Wi-Fi: \(state(CWWiFiClient().interface()?.powerOn())), Bluetooth: \(bt)")
        print("    \(WiFiPage.diagnose())")
        print("    Night Shift: \(state(PrivateAPI.nightShift())), chế độ tối: \(state(PrivateAPI.setDarkTheme != nil ? PrivateAPI.getDarkTheme?() : nil))")
        let out = ZAudioHAL.defaultDevice(output: true)
        let inp = ZAudioHAL.defaultDevice(output: false)
        let mic = inp != 0 && ZAudioHAL.hasMute(inp, output: false)
            ? (ZAudioHAL.isMuted(inp, output: false) ? "đang tắt tiếng" : "đang mở") : "không có nút tắt tiếng"
        print("    loa: âm lượng \(ZAudioHAL.canSetVolume(out, output: true) ? "chỉnh được" : "cố định"), "
              + "tắt tiếng \(ZAudioHAL.hasMute(out, output: true) ? "được" : "không"); micro: \(mic)")
    }

    #if DEBUG
    /// Chỉ `--render-ui`: số liệu mẫu, không đọc máy thật.
    func previewSample() {
        previewing = true
        outputs = [ZAudioDevice(id: 1, uid: "mbp", name: L("Loa MacBook Air", "MacBook Air Speakers")),
                   ZAudioDevice(id: 2, uid: "tv", name: "LG TV SSCR2"),
                   ZAudioDevice(id: 3, uid: "pods", name: "AirPods Pro")]
        outputID = 1
        volume = 0.62
        volumeSettable = true
        muteSettable = true
        micLive = true
        wifi = true
        bluetooth = true
        nightShift = false
        darkMode = true
        displays = [BrightnessTarget(id: 11, name: L("Màn hình tích hợp", "Built-in Display")),
                    BrightnessTarget(id: 12, name: "LG TV SSCR2")]
        brightness = [11: 0.8, 12: 0.55]
        currentSSID = "Nhà Hùng 5G"
    }
    #endif
}

// MARK: - API riêng

extension PrivateAPI {
    static let ioBluetooth = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)

    // Bật / tắt Bluetooth (cách của blueutil): 1 = bật.
    typealias BluetoothPowerGetFn = @convention(c) () -> Int32
    typealias BluetoothPowerSetFn = @convention(c) (Int32) -> Void
    static let bluetoothPower = sym(ioBluetooth, "IOBluetoothPreferenceGetControllerPowerState", BluetoothPowerGetFn.self)
    static let setBluetoothPower = sym(ioBluetooth, "IOBluetoothPreferenceSetControllerPowerState", BluetoothPowerSetFn.self)

    // Chế độ tối của cả hệ thống.
    typealias GetDarkThemeFn = @convention(c) () -> Bool
    typealias SetDarkThemeFn = @convention(c) (Bool) -> Void
    static let getDarkTheme = sym(skyLight, "SLSGetAppearanceThemeLegacy", GetDarkThemeFn.self)
    static let setDarkTheme = sym(skyLight, "SLSSetAppearanceThemeLegacy", SetDarkThemeFn.self)

    /// Night Shift: lớp `CBBlueLightClient` của CoreBrightness. Tạo mỗi lần dùng rồi bỏ, không giữ kết nối.
    private static func blueLightClient() -> NSObject? {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        return cls.init()
    }

    /// nil = không đọc được (ẩn ô).
    static func nightShift() -> Bool? {
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let c = blueLightClient(), c.responds(to: sel) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let get = unsafeBitCast(c.method(for: sel), to: Fn.self)
        // Struct trạng thái 40 byte trên macOS 26: byte 0 active, byte 1 enabled (đang bật). Cấp dư cho chắc.
        var status = [UInt8](repeating: 0, count: 128)
        let ok = status.withUnsafeMutableBytes { get(c, sel, $0.baseAddress!) }
        return ok ? status[1] != 0 : nil
    }

    static func setNightShift(_ on: Bool) -> Bool {
        let sel = NSSelectorFromString("setEnabled:")
        guard let c = blueLightClient(), c.responds(to: sel) else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        return unsafeBitCast(c.method(for: sel), to: Fn.self)(c, sel, on)
    }
}

// MARK: - Giao diện

struct NotchControlsView: View {
    let model: NotchSurface
    let controls: QuickControls

    var body: some View {
        Group {
            switch controls.page {
            case .main: main
            case .outputs:
                ControlsPicker(title: L("Loa", "Output"), items: controls.outputs.map { ($0.id, $0.name) },
                               selected: controls.outputID, onBack: { controls.go(.main) }) { controls.selectOutput($0) }
            case .displays:
                ControlsPicker(title: L("Màn hình", "Display"), items: controls.displays.map { ($0.id, $0.name) },
                               selected: controls.target(own: ownDisplay)?.id ?? 0,
                               onBack: { controls.go(.main) }) { controls.selectDisplay($0) }
            case .wifi:
                if let page = controls.wifiPage { WiFiListView(model: model, controls: controls, page: page) }
            case .bluetooth:
                if let page = controls.bluetoothPage { BluetoothListView(controls: controls, page: page) }
            }
        }
        .onAppear { controls.show(on: model) }
        .onDisappear { controls.hide(on: model) }
    }

    private var ownDisplay: CGDirectDisplayID? {
        NSScreen.screens.first { ($0.uuidString ?? "\($0.displayID)") == model.screenID }?.displayID
    }

    private var main: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 8) {
                volumeCard
                brightnessCard
                batteryRow
            }
            .frame(maxWidth: .infinity)
            tiles.frame(width: 236)
        }
    }

    // MARK: Âm lượng, độ sáng

    private var volumeCard: some View {
        ControlCard {
            Button { controls.toggleMute() } label: {
                ControlIcon(symbol: MediaKeyEvent.volumeSymbol(controls.volume, muted: controls.muted))
            }
            .buttonStyle(.plain)
            .disabled(!controls.muteSettable)
            .help(controls.muted ? L("Bật tiếng", "Unmute") : L("Tắt tiếng", "Mute"))
            if controls.volumeSettable {
                ControlSlider(value: controls.muted ? 0 : controls.volume) { controls.setVolume($0) }
                ControlPercent(value: controls.muted ? 0 : controls.volume)
            } else {
                Text(L("Chỉnh âm lượng trên chính loa này", "Use this output's own volume control"))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ControlChip(title: controls.outputName, help: L("Chọn loa", "Choose output")) { controls.go(.outputs) }
        }
    }

    @ViewBuilder private var brightnessCard: some View {
        let target = controls.target(own: ownDisplay)
        let value = target.flatMap { controls.brightness[$0.id] } ?? 0
        ControlCard {
            ControlIcon(symbol: value < 0.5 ? "sun.min.fill" : "sun.max.fill")
            if let target {
                ControlSlider(value: value) { controls.setBrightness(target.id, $0) }
                ControlPercent(value: value)
                if controls.displays.count > 1 {
                    ControlChip(title: target.name, help: L("Chọn màn hình", "Choose display")) { controls.go(.displays) }
                }
            } else {
                Text(L("Bật module Màn hình để chỉnh màn ngoài", "Turn on Displays to dim external screens"))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Pin

    @ViewBuilder private var batteryRow: some View {
        if let b = model.battery {
            let module = ModuleManager.shared.module(BatteryModule.self)
            Button {
                SettingsWindowController.shared.show(module != nil ? BatteryModule.id : NotchModule.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: NotchExpandedView.batterySymbol(b))
                        .foregroundStyle(b.externalConnected ? Color.green : (b.percent <= 10 ? Color(hex: 0xFF5F57) : .white))
                    Text("\(b.percent)%").font(.system(size: 12, weight: .bold)).monospacedDigit()
                    Text(Self.batteryDetail(b, limit: module?.limitText))
                        .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    if ProcessInfo.processInfo.isLowPowerModeEnabled {
                        Image(systemName: "leaf.fill").foregroundStyle(Color.yellow.opacity(0.85))
                            .help(L("Đang bật Chế độ nguồn điện thấp", "Low Power Mode is on"))
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 6)
                .frame(height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Mở cài đặt pin", "Open battery settings"))
        }
    }

    /// "Đang sạc · giới hạn 80%", "Còn 4 giờ 12 phút".
    static func batteryDetail(_ b: BatterySnapshot, limit: String?) -> String {
        var parts: [String] = []
        if b.isCharging {
            parts.append(L("Đang sạc", "Charging"))
        } else if b.externalConnected {
            parts.append(L("Đã cắm sạc", "Plugged in"))
        } else if let m = b.timeRemaining {
            parts.append(m >= 60 ? L("Còn \(m / 60) giờ \(m % 60) phút", "\(m / 60)h \(m % 60)m left")
                                 : L("Còn \(m) phút", "\(m)m left"))
        } else {
            parts.append(L("Đang dùng pin", "On battery"))
        }
        if let limit { parts.append(limit) }
        return parts.joined(separator: " · ")
    }

    // MARK: Ô bật / tắt

    private var tiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            if let on = controls.wifi {
                ControlTile(title: on ? (controls.currentSSID ?? "Wi-Fi") : "Wi-Fi", on: on,
                            help: on ? L("Tắt Wi-Fi", "Turn Wi-Fi off") : L("Bật Wi-Fi", "Turn Wi-Fi on"),
                            detail: { controls.go(.wifi) },
                            action: controls.toggleWiFi) {
                    Image(systemName: on ? "wifi" : "wifi.slash")
                }
            }
            if let on = controls.bluetooth {
                ControlTile(title: "Bluetooth", on: on,
                            help: on ? L("Tắt Bluetooth", "Turn Bluetooth off") : L("Bật Bluetooth", "Turn Bluetooth on"),
                            detail: { controls.go(.bluetooth) },
                            action: controls.toggleBluetooth) {
                    BluetoothGlyph()
                        .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        .frame(width: 9, height: 15)
                }
            } else if controls.bluetoothNeedsPermission {
                ControlTile(title: "Bluetooth", on: false,
                            help: L("Cần quyền Bluetooth, bấm để cho phép", "Needs Bluetooth access, click to allow"),
                            action: controls.requestBluetooth) {
                    BluetoothGlyph()
                        .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        .frame(width: 9, height: 15)
                        .opacity(0.45)
                }
            }
            if let live = controls.micLive {
                ControlTile(title: L("Micro", "Mic"), on: live,
                            help: live ? L("Tắt tiếng micro", "Mute microphone") : L("Bật micro", "Unmute microphone"),
                            action: controls.toggleMic) {
                    Image(systemName: live ? "mic.fill" : "mic.slash.fill")
                }
            }
            if let on = controls.nightShift {
                ControlTile(title: "Night Shift", on: on,
                            help: on ? L("Tắt Night Shift", "Turn Night Shift off")
                                     : L("Bật Night Shift tới sáng mai", "Turn Night Shift on until tomorrow"),
                            action: controls.toggleNightShift) {
                    Image(systemName: "moon.stars.fill")
                }
            }
            if let on = controls.darkMode {
                ControlTile(title: L("Chế độ tối", "Dark Mode"), on: on,
                            help: on ? L("Chuyển sang giao diện sáng", "Switch to Light") : L("Chuyển sang giao diện tối", "Switch to Dark"),
                            action: controls.toggleDarkMode) {
                    Image(systemName: "circle.lefthalf.filled")
                }
            }
            if let keepAwake = ModuleManager.shared.module(KeepAwakeModule.self) {
                ControlTile(title: L("Giữ máy thức", "Keep Awake"), on: keepAwake.isActive,
                            help: keepAwake.isActive ? keepAwake.statusText : L("Không cho máy ngủ tới khi tắt", "Stay awake until turned off"),
                            action: { keepAwake.isActive ? keepAwake.deactivate() : keepAwake.activate(minutes: nil) }) {
                    Image(systemName: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                }
            }
        }
    }
}

// MARK: - Thành phần

/// Khung một hàng: icon, thanh trượt, %, chip chọn thiết bị.
private struct ControlCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 10)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
    }
}

private struct ControlIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .frame(width: 28, height: 28)
            .background(Circle().fill(.white.opacity(0.1)))
            .contentShape(Circle())
    }
}

private struct ControlPercent: View {
    let value: Double

    var body: some View {
        Text("\(Int((value * 100).rounded()))%")
            .font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.75))
            .frame(width: 36, alignment: .trailing)
    }
}

/// Tên loa / màn, bấm để mở trang chọn.
private struct ControlChip: View {
    let title: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white.opacity(hover ? 0.95 : 0.7))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(.white.opacity(hover ? 0.16 : 0.09)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 150, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Thanh trượt riêng (Slider của hệ thống không hợp nền đen): kéo hoặc bấm vào chỗ bất kỳ. Dùng cả cho âm lượng của
/// trình phát (tô màu ảnh bìa).
struct ControlSlider: View {
    let value: Double
    var tint: Color = ZTheme.blue.light
    let onChange: (Double) -> Void
    @State private var drag: Double?
    @State private var hover = false

    var body: some View {
        GeometryReader { g in
            let frac = min(max(drag ?? value, 0), 1)
            let h: CGFloat = hover || drag != nil ? 7 : 5
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14)).frame(height: h)
                Capsule().fill(tint).frame(width: max(h, g.size.width * frac), height: h)
                Circle().fill(.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .offset(x: (g.size.width - 14) * frac)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard g.size.width > 0 else { return }
                    let f = min(max(v.location.x / g.size.width, 0), 1)
                    drag = f
                    onChange(f)
                }
                .onEnded { _ in drag = nil })
        }
        .frame(height: 20)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// Ô bật / tắt: bật thì nền màu, tắt thì nền mờ. `detail` thêm nút › mở Cài đặt hệ thống.
private struct ControlTile<Icon: View>: View {
    let title: String
    let on: Bool
    let help: String
    var detail: (() -> Void)?
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                icon.font(.system(size: 15, weight: .semibold)).frame(height: 17)
                Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .foregroundStyle(on ? Color.black.opacity(0.82) : .white.opacity(0.85))
            .background(shape.fill(on ? ZTheme.blue.light.opacity(hover ? 0.88 : 1) : .white.opacity(hover ? 0.14 : 0.08)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if let detail {
                Button(action: detail) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(on ? Color.black.opacity(0.6) : .white.opacity(0.5))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(3)
                .help(L("Xem danh sách", "Show list"))
            }
        }
        .onHover { hover = $0 }
        .help(help)
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

/// Trang chọn loa / màn: hai cột, bấm một dòng để chọn, ‹ để quay lại.
private struct ControlsPicker: View {
    let title: String
    let items: [(id: UInt32, name: String)]
    let selected: UInt32
    let onBack: () -> Void
    let onSelect: (UInt32) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlsPageHeader(title: title, onBack: onBack) { EmptyView() }
            ControlsGrid {
                ForEach(items, id: \.id) { item in
                    ControlsListRow(title: item.name, selected: item.id == selected, action: { onSelect(item.id) }) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(ZTheme.blue.light)
                            .opacity(item.id == selected ? 1 : 0)
                    } trailing: {
                        EmptyView()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Chữ ᛒ của Bluetooth (SF Symbols không có).
struct BluetoothGlyph: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        var path = Path()
        path.move(to: p(0, 0.27))
        path.addLine(to: p(1, 0.73))
        path.addLine(to: p(0.5, 1))
        path.addLine(to: p(0.5, 0))
        path.addLine(to: p(1, 0.27))
        path.addLine(to: p(0, 0.73))
        return path
    }
}
