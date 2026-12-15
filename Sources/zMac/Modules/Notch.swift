import AppKit
import IOKit.ps
import Observation
import SwiftUI
import UniformTypeIdentifiers
import ZMacShared

// Notch kiểu NotchNook.
// - Lúc thu gọn: một panel đúng bằng notch, chỉ có NSTrackingArea. Không global mouse monitor, không timer.
//   Nhạc / HUD làm notch phình ra; mặc định chỉ sang trái vì bên phải notch là icon menu bar (sẽ bị che).
//   Cửa sổ vì thế không đối xứng quanh notch: SwiftUI vẽ trên một "canvas" luôn căn giữa notch (NSHostingView
//   đặt trong một view chứa), cửa sổ chỉ là khung cắt. Đổi khung cửa sổ không làm hình nhảy.
// - Rê chuột vào: phóng cửa sổ ra kích thước mở ngay (trong suốt) rồi animate hình đen trong SwiftUI.
//   Thu lại: animate hình nhỏ lại rồi mới thu cửa sổ. Cây view lúc mở bị gỡ khỏi view tree khi thu gọn.
// - Nhạc: distributed notification của Music / Spotify. Điều khiển bằng phím media (mọi trình phát).
// - Báo pin khi cắm sạc, cảnh báo pin yếu: IOPS run loop source (theo sự kiện).
// - Phím âm lượng / độ sáng: MediaKeyTap (chỉ NX_SYSDEFINED) chỉnh rồi hiện mức trên hai cánh, thay HUD macOS.

@MainActor @Observable
final class NotchModule: ZModule {
    static let id = "notch"
    static var name: String { "Notch" }
    static let replaces = "NotchNook"
    static let symbol = "rectangle.topthird.inset.filled"
    static var summary: String {
        L("Rê chuột vào notch để xem nhạc, lời bài hát, lịch, để tạm file, bật tắt nhanh Wi-Fi, Bluetooth, Night Shift. Âm lượng, độ sáng, pin hiện ở hai cánh notch.",
          "Hover the notch for music, lyrics, your calendar, a file shelf and quick toggles for Wi-Fi, Bluetooth and Night Shift. Volume, brightness and battery show beside it.")
    }
    static var defaultEnabled: Bool { MainActor.assumeIsolated { Hardware.notchScreen != nil } }

    enum Tab { case nowPlaying, controls, calendar, shelf, pet, timer, activity, team }

    // MARK: Cài đặt

    var showOnNonNotch = Pref.bool("notch.fakeNotch", false) {
        didSet { Pref.set("notch.fakeNotch", showOnNonNotch); rebuild() }
    }
    /// Màn hiện notch: "" = tự động (màn có notch thật; không có thì màn chính nếu bật notch giả),
    /// còn lại là UUID màn hình. Màn đã chọn bị rút thì lùi về tự động.
    var screenID = Pref.string("notch.screen", "") {
        didSet { Pref.set("notch.screen", screenID); if started { rebuild() } }
    }
    /// Màn không có notch thật (TV, màn ngoài): ẩn khi app khác toàn màn hình để không che video.
    /// Màn có notch thì macOS luôn chừa dải đen quanh camera, notch không che gì nên vẫn hiện.
    var hideInFullScreen = Pref.bool("notch.hideFullScreen", true) {
        didSet { Pref.set("notch.hideFullScreen", hideInFullScreen); surfaces.forEach { $0.applyCollectionBehavior() } }
    }
    /// Cuộn trên dải trên cùng của notch để chỉnh âm lượng.
    var scrollVolume = Pref.bool("notch.scrollVolume", true) {
        didSet { Pref.set("notch.scrollVolume", scrollVolume) }
    }
    /// Bấm chuột giữa lên notch để phát / dừng.
    /// Báo trên notch khi một app bắt đầu dùng micro, hoặc camera bật.
    var privacyAlert = Pref.bool("notch.micAlert", true) {
        didSet { Pref.set("notch.micAlert", privacyAlert); syncCamera() }
    }
    var middleClickPlay = Pref.bool("notch.middleClick", true) {
        didSet { Pref.set("notch.middleClick", middleClickPlay) }
    }
    var chargingHUD = Pref.bool("notch.chargingHUD", true) {
        didSet { Pref.set("notch.chargingHUD", chargingHUD) }
    }
    /// Phím âm lượng / độ sáng hiện trên notch thay HUD macOS (cần quyền Trợ năng).
    var mediaKeysHUD = Pref.bool("notch.mediaKeys", true) {
        didSet { Pref.set("notch.mediaKeys", mediaKeysHUD); mediaKeysHUD ? startMediaKeys(prompt: true) : stopMediaKeys() }
    }
    var lowBatteryAlert = Pref.bool("notch.lowBattery", true) {
        didSet { Pref.set("notch.lowBattery", lowBatteryAlert); if !lowBatteryAlert { dismissAlert() } }
    }
    /// Mốc báo đầu tiên (%); sau đó báo thêm ở 10% và 5%.
    var lowBatteryLevel = Pref.int("notch.lowBatteryLevel", 20) {
        didSet { Pref.set("notch.lowBatteryLevel", lowBatteryLevel) }
    }
    var liveActivity = Pref.bool("notch.liveActivity", true) {
        didSet { Pref.set("notch.liveActivity", liveActivity); relayout(open: false) }
    }
    /// Không có bài đang phát mà một app vẫn phát âm thanh (họp Meet, Zoom, video không báo "Đang phát"): hiện icon app
    /// kèm sóng lúc thu gọn. Cần module Âm thanh (nó biết app nào đang phát ra loa).
    var audioActivity = Pref.bool("notch.audioActivity", true) {
        didSet { Pref.set("notch.audioActivity", audioActivity); updateAudioActivity() }
    }
    /// Hiện hai bên notch, đối xứng (mặc định): trái nhạc, phải thú cưng. Tắt thì chỉ phình sang trái để không che
    /// icon menu bar sát notch.
    var wingsBothSides = Pref.bool("notch.wingsBothSides", true) {
        didSet { Pref.set("notch.wingsBothSides", wingsBothSides); relayout(open: false) }
    }
    var hoverDelay = Pref.double("notch.hoverDelay", 0.08) {
        didSet { Pref.set("notch.hoverDelay", hoverDelay) }
    }
    /// Lời bài hát (lrclib.net). Tắt sẵn vì phải gọi mạng; bấm nút Lời trong trình phát sẽ hỏi bật.
    /// Lời bài hát (lrclib.net). Tắt sẵn vì phải gọi mạng. Bật thì mọi bài đều có lời dưới trình phát (không có thì báo
    /// không tìm thấy); chưa bật thì chỗ đó hỏi bật, bấm "Không" thì ẩn hẳn (`lyricsDismissed`).
    var lyricsEnabled = Pref.bool("notch.lyrics", false) {
        didSet {
            Pref.set("notch.lyrics", lyricsEnabled)
            if lyricsEnabled { lyricsDismissed = false } else { lyrics.clear() }
            lockScreen?.update()   // trình phát đầy đủ cao thêm phần lời
            relayout(open: true)
        }
    }
    /// Trình phát trên màn hình khoá. Tắt sẵn: dùng API riêng (SkyLight), và ai nhìn màn hình khoá cũng thấy bài.
    var lockScreenStyle = LockScreenStyle(rawValue: Pref.string("notch.lockScreen", "off")) ?? .off {
        didSet { Pref.set("notch.lockScreen", lockScreenStyle.rawValue); syncLockScreen() }
    }
    var lockScreenWhen = LockScreenWhen(rawValue: Pref.string("notch.lockScreenWhen", "playing")) ?? .playing {
        didSet { Pref.set("notch.lockScreenWhen", lockScreenWhen.rawValue); lockScreen?.update() }
    }
    /// Đã bấm "Không" ở lời mời bật lời bài hát: không hiện chỗ lời dưới trình phát nữa (bật lại trong Cài đặt).
    var lyricsDismissed = Pref.bool("notch.lyricsDismissed", false) {
        didSet {
            Pref.set("notch.lyricsDismissed", lyricsDismissed)
            relayout(open: true)
        }
    }
    /// Ảnh bìa Spotify từ i.scdn.co khi macOS còn giữ trình phát khác. Tắt sẵn vì phải gọi mạng.
    var spotifyArtwork = Pref.bool("notch.spotifyArtwork", false) {
        didSet {
            Pref.set("notch.spotifyArtwork", spotifyArtwork)
            nowPlaying.fetchesSpotifyArtwork = spotifyArtwork
        }
    }
    /// Bấm vào notch mới mở (thay vì rê chuột vào).
    var openOnClick = Pref.bool("notch.openOnClick", false) {
        didSet { Pref.set("notch.openOnClick", openOnClick) }
    }

    // MARK: Trạng thái (view đọc)

    /// Notch trên từng màn (cửa sổ, kích thước, mở / thu). Rỗng = không có chỗ hiện.
    private(set) var surfaces: [NotchSurface] = []
    /// Tab dùng chung cho mọi màn.
    var tab: Tab = .nowPlaying {
        didSet {
            guard tab != oldValue else { return }
            // Tab TeamLink to hơn các tab khác.
            relayout(open: true)
            if tab == .team { team?.markRead() } else { surfaces.forEach { $0.releaseKey() } }
        }
    }
    /// Thông báo ngắn hai bên notch lúc thu gọn (cắm sạc, âm lượng, độ sáng, hạn mức Claude đặt lại).
    private(set) var hud: NotchHUD?
    /// Thẻ nhắc thả xuống dưới notch (pin yếu).
    private(set) var alert: NotchAlert?
    private(set) var track: NowPlayingTrack?
    /// App đang phát âm thanh (không phải bài "Đang phát") để hiện sóng lúc thu gọn.
    private(set) var audioActivityApp: String?
    /// App đang phát ra loa → lúc bắt đầu phát (giây kể từ 1970), do module Âm thanh báo.
    @ObservationIgnored private var audioApps: [String: Double] = [:]
    @ObservationIgnored private var audioActivityWork: DispatchWorkItem?
    private(set) var shelf: [URL] = []
    private(set) var battery: BatterySnapshot?
    private(set) var hasTarget = false
    /// Claude Code đang chờ người dùng duyệt: giữ notch mở tới khi trả lời xong.
    private(set) var claudeAttention = false
    /// Đã nhận phím âm lượng / độ sáng (có quyền Trợ năng).
    private(set) var mediaKeysActive = false
    /// App đang dùng micro (bundle id), do module Âm thanh báo.
    private(set) var micApps: Set<String> = []
    /// Có camera đang bật (app nào thì macOS không cho biết).
    private(set) var cameraOn = false
    /// Hẹn giờ dùng chung cho mọi màn.
    let timer = NotchTimer()
    /// Tab Điều khiển: chỉ đọc / nghe hệ thống khi tab đang hiện.
    let controls = QuickControls()
    /// Tab Hệ thống: chỉ lấy mẫu (mỗi giây) khi tab đang hiện.
    let activity = ActivityMonitor()
    /// Hàng trên lúc mở có chip micro / camera.
    var showsPrivacyChip: Bool { !micApps.isEmpty || cameraOn }

    // MARK: Nội bộ

    @ObservationIgnored private var hudWork: DispatchWorkItem?
    @ObservationIgnored private var alertWork: DispatchWorkItem?
    @ObservationIgnored private var keyTap: MediaKeyTap?
    @ObservationIgnored private var axObserver: NSObjectProtocol?
    @ObservationIgnored private var lastPercent: Int?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var powerSource: CFRunLoopSource?
    @ObservationIgnored private var lastExternal: Bool?
    @ObservationIgnored private let nowPlaying = NowPlayingMonitor()
    @ObservationIgnored let lyrics = LyricsStore()
    @ObservationIgnored private var camera: CameraWatcher?
    /// Chỉ có khi tuỳ chọn màn hình khoá khác Tắt và module đang chạy.
    @ObservationIgnored private var lockScreen: LockScreenPlayer?
    @ObservationIgnored private var started = false
    #if DEBUG
    /// Chỉ `--render-ui`: notch xem trước, xem `previewSurface`.
    @ObservationIgnored var previewStore: NotchSurface?
    #endif

    init() {}

    func start() {
        loadShelf()
        battery = BatteryReader.snapshot()
        lastExternal = battery?.externalConnected
        lastPercent = battery?.percent
        nowPlaying.onChange = { [weak self] t in self?.trackChanged(t) }
        nowPlaying.fetchesSpotifyArtwork = spotifyArtwork
        nowPlaying.start()
        audioAppsChanged(ModuleManager.shared.module(AudioModule.self)?.activeApps ?? [])
        // App đã dùng micro từ trước khi notch chạy: ghi nhận, không báo như app mới.
        micApps = ModuleManager.shared.module(AudioModule.self)?.micApps ?? []
        startPower()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        rebuild()
        if mediaKeysHUD { startMediaKeys(prompt: false) }
        started = true
        syncLockScreen()
        timer.onChange = { [weak self] in self?.relayout(open: false) }
        timer.onFinish = { [weak self] f in self?.timerFinished(f) }
        syncCamera()
    }

    func stop() {
        started = false
        syncCamera()
        timer.cancel()
        timer.onChange = nil
        controls.hideAll()
        activity.hideAll()
        timer.onFinish = nil
        micApps = []
        lockScreen?.stop()
        lockScreen = nil
        stopMediaKeys()
        ModuleManager.shared.module(ClaudeModule.self)?.passAll()
        claudeAttention = false
        nowPlaying.stop()
        nowPlaying.onChange = nil
        stopPower()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for w in [hudWork, alertWork, audioActivityWork] { w?.cancel() }
        hudWork = nil; alertWork = nil; audioActivityWork = nil
        audioApps = [:]
        audioActivityApp = nil
        alert = nil
        closeSurfaces()
        NotchIcons.cache.removeAll()
        NotchIcons.names.removeAll()
        lyrics.clear()
        track = nil
        hasTarget = false
    }

    // MARK: Kích thước

    var showsLiveActivity: Bool { liveActivity && liveTrack != nil }

    /// Thứ hiện lúc thu gọn: bài đang phát, hoặc app đang phát âm thanh (icon app thay ảnh bìa, không có tên bài).
    var liveTrack: NowPlayingTrack? {
        if let track, track.isPlaying { return track }
        guard let app = audioActivityApp else { return nil }
        return NowPlayingTrack(bundleID: app, title: "", artist: "", album: "", isPlaying: true, duration: nil,
                               position: nil, updatedAt: .distantPast, artwork: nil)
    }

    /// Thú cưng ngồi cạnh notch khi không có nhạc / HUD.
    var pet: PetModule? {
        guard let p = ModuleManager.shared.module(PetModule.self), p.showInNotch else { return nil }
        return p
    }
    /// Hai bên: thú cưng ngồi bên phải cả khi có nhạc. Chỉ bên trái: nhường chỗ cho nhạc.
    var showsPet: Bool { pet != nil && hud == nil && !showsTimer && (wingsBothSides || !showsLiveActivity) }
    /// Đang hẹn giờ: vòng đếm ngược thay chỗ thú cưng (hai bên) hoặc nhạc (chỉ bên trái).
    var showsTimer: Bool { timer.isActive && hud == nil }

    /// Module khác (thú cưng) đổi thứ hiện lúc thu gọn.
    func refreshCollapsed() {
        if tab == .pet && ModuleManager.shared.module(PetModule.self) == nil { tab = .nowPlaying }
        relayout(open: false)
    }

    /// Claude hỏi lại (câu hỏi dài, nhiều lựa chọn) hay xin duyệt kế hoạch: notch cao thêm cho đủ chữ.
    var claudeExtraHeight: CGFloat {
        guard let r = ModuleManager.shared.module(ClaudeModule.self)?.pending.first else { return 0 }
        if !r.questions.isEmpty { return 80 }
        return r.isPlan ? 60 : 0
    }

    /// Thẻ Claude đổi: notch đang mở thì đổi kích thước theo.
    func refreshExpanded() {
        relayout(open: true)
    }

    /// Tab Điều khiển đang chờ hộp hỏi quyền của macOS (giữa màn hình): không thu notch tới khi có trả lời.
    var holdsOpen: Bool {
        (tab == .controls && controls.wifiPage?.awaitingPermission == true) || calendar?.awaitingPermission == true
    }

    /// Module Lịch tắt: rời tab Lịch.
    func calendarStopped() {
        if tab == .calendar { tab = .nowPlaying }
    }

    /// Thôi giữ: notch đang mở thu lại sau `seconds` giây nếu chuột không ở trên đó.
    func releaseHold(after seconds: Double) {
        for s in surfaces where s.open { s.scheduleCollapse(after: seconds) }
    }

    var team: TeamModule? { ModuleManager.shared.module(TeamModule.self) }
    var showsTeam: Bool { tab == .team && team != nil }
    /// Đang nhìn khung chat TeamLink trên một notch nào đó (tin mới không cần thẻ báo).
    var isShowingTeam: Bool { surfaces.contains { $0.isShowingTeam } }

    var calendar: CalendarModule? { ModuleManager.shared.module(CalendarModule.self) }
    /// Tab Nhạc đang hiện lời dưới trình phát (cỡ notch không đổi, xem `NotchSurface.expandedSize`).
    var showsInlineLyrics: Bool {
        (lyricsEnabled || !lyricsDismissed) && track != nil && tab == .nowPlaying
            && ModuleManager.shared.module(ClaudeModule.self)?.pending.isEmpty != false
    }

    var showsClaudeUsage: Bool {
        guard let c = ModuleManager.shared.module(ClaudeModule.self), c.showUsage else { return false }
        return c.usage?.hasLimits == true
    }

    /// Giá trị `notch.screen` cho "mọi màn hình".
    static let allScreens = "all"

    /// Vị trí trên các màn: mọi màn; màn người dùng chọn (nếu còn cắm); hoặc tự động: màn có notch thật, không có thì
    /// giữa mép trên màn chính (nếu bật notch giả).
    private func placements() -> [NotchPlacement] {
        let screens = NSScreen.screens
        if screenID == Self.allScreens { return screens.compactMap { place(on: $0, virtual: true) } }
        if !screenID.isEmpty, let s = screens.first(where: { $0.uuidString == screenID }), let p = place(on: s, virtual: true) {
            return [p]
        }
        if let s = Hardware.notchScreen, let p = place(on: s, virtual: false) { return [p] }
        guard showOnNonNotch, let s = screens.first, let p = place(on: s, virtual: true) else { return [] }
        return [p]
    }

    /// Màn có notch thật: đúng chỗ camera. Màn không có (`virtual`): notch giả rộng 180 ở giữa mép trên, cao bằng
    /// menu bar.
    private func place(on s: NSScreen, virtual: Bool) -> NotchPlacement? {
        let id = s.uuidString ?? "\(s.displayID)"
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, r.minX > l.maxX {
            return NotchPlacement(screenID: id, screenFrame: s.frame, midX: (l.maxX + r.minX) / 2, top: s.frame.maxY,
                                  width: r.minX - l.maxX, height: s.safeAreaInsets.top, hardware: true)
        }
        guard virtual else { return nil }
        let menu = s.frame.maxY - s.visibleFrame.maxY
        return NotchPlacement(screenID: id, screenFrame: s.frame, midX: s.frame.midX, top: s.frame.maxY,
                              width: 180, height: menu > 0 ? menu : NSStatusBar.system.thickness + 2, hardware: false)
    }

    struct ScreenChoice: Identifiable {
        let id: String
        let name: String
    }

    /// Màn để chọn trong Cài đặt: UUID và tên.
    static var screenChoices: [ScreenChoice] {
        NSScreen.screens.compactMap { s in s.uuidString.map { ScreenChoice(id: $0, name: s.localizedName) } }
    }

    // MARK: Các màn

    /// Dựng lại notch trên từng màn (mở app, đổi màn hình, đổi màn hiện).
    private func rebuild() {
        closeSurfaces()
        surfaces = placements().map { NotchSurface(module: self, place: $0) }
        surfaces.forEach { $0.show() }
        hasTarget = !surfaces.isEmpty
        // Không còn chỗ hiện thẻ duyệt: trả yêu cầu Claude về terminal.
        guard hasTarget else { ModuleManager.shared.module(ClaudeModule.self)?.passAll(); return }
        if claudeAttention { primarySurface?.openFromElsewhere() }
    }

    private func closeSurfaces() {
        surfaces.forEach { $0.close() }
        surfaces = []
    }

    /// Đổi kích thước các notch đang mở (`open` = true) hoặc đang thu gọn theo nội dung mới.
    func relayout(open: Bool) {
        for s in surfaces where s.open == open { s.updateLayout() }
    }

    /// Notch trên màn đang có con trỏ chuột; không có thì màn có notch thật, rồi màn đầu tiên.
    var primarySurface: NotchSurface? {
        let p = NSEvent.mouseLocation
        return surfaces.first { NSMouseInRect(p, $0.screenFrame, false) } ?? surfaces.first { $0.onHardwareNotch } ?? surfaces.first
    }

    /// Module khác mở / thu notch (TeamLink, Claude): mở ở màn đang có chuột, thu thì thu hết.
    func setOpen(_ value: Bool) {
        if value { primarySurface?.openFromElsewhere() } else { surfaces.forEach { $0.setOpen(false) } }
    }

    /// Một notch vừa mở: làm mới những thứ chỉ hiện khi mở.
    func surfaceOpened(_ s: NotchSurface) {
        battery = BatteryReader.snapshot()
        // Đang nhìn notch: hỏi lại hạn mức Claude nếu bật (tối đa 2 phút một lần), đọc lại pin thiết bị.
        ModuleManager.shared.module(ClaudeModule.self)?.fetchUsage()
        ModuleManager.shared.module(DevicesModule.self)?.notchOpened()
        // Thẻ tin TeamLink: mở thẳng cuộc trò chuyện đó.
        if let a = alert, a.opensTeam, let team {
            team.target = a.teamPeer.flatMap { p in team.members.contains { $0.device == p } ? p : nil }
            tab = .team
        }
        // Mở notch là đã thấy thẻ nhắc: thu lại thì không thả xuống nữa (cả trên màn kia).
        alertWork?.cancel()
        if alert != nil {
            alert = nil
            for o in surfaces where o !== s && !o.open { o.updateLayout() }
        }
        if tab == .team { team?.markRead() }
    }

    // MARK: TeamLink

    /// Module TeamLink bật / tắt / đổi team.
    func teamChanged() {
        if tab == .team && team == nil { tab = .nowPlaying }
        relayout(open: true)
    }

    func showTeamAlert(_ a: NotchAlert, seconds: Double) {
        showAlert(a, seconds: seconds)
    }

    /// Mở notch ở tab TeamLink (từ bảng menu bar), trên màn đang có chuột. Chuột không vào notch thì vài giây sau tự thu.
    func openTeam() {
        guard let s = primarySurface, team != nil else { return }
        tab = .team
        s.openFromElsewhere(collapseAfter: 6)
    }

    // MARK: Claude Code

    var canShowClaude: Bool { !surfaces.isEmpty }

    func setClaudeAttention(_ on: Bool) {
        guard claudeAttention != on else { return }
        claudeAttention = on
        if on {
            ModuleManager.shared.module(PetModule.self)?.poke()
            // Mở trên màn đang có chuột (người dùng đang nhìn đó). Màn kia vẫn rê chuột vào là thấy thẻ.
            primarySurface?.openFromElsewhere()
        } else {
            for s in surfaces where s.open { s.scheduleCollapse(after: 0.6) }
        }
    }

    // MARK: Kéo thả file

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            _ = p.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.addToShelf(url) } }
            }
        }
        tab = .shelf
        return accepted
    }

    // MARK: Kệ file

    private func loadShelf() {
        let paths = UserDefaults.standard.stringArray(forKey: "notch.shelf") ?? []
        shelf = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if shelf.count != paths.count { saveShelf() }
    }

    private func saveShelf() {
        UserDefaults.standard.set(shelf.map(\.path), forKey: "notch.shelf")
    }

    func addToShelf(_ url: URL) {
        guard url.isFileURL else { return }
        let u = url.standardizedFileURL
        guard !shelf.contains(where: { $0.path == u.path }) else { return }
        shelf.append(u)
        saveShelf()
    }

    func removeFromShelf(_ url: URL) {
        shelf.removeAll { $0.path == url.path }
        saveShelf()
    }

    func clearShelf() {
        shelf.removeAll()
        saveShelf()
    }

    func airDropShelf() {
        let items = shelf.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !items.isEmpty, let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: items) else { return }
        s.perform(withItems: items)
    }

    // MARK: Nhạc

    private func trackChanged(_ t: NowPlayingTrack?) {
        let wasLive = showsLiveActivity
        let hadLyrics = showsInlineLyrics
        if t?.title != track?.title || t?.isPlaying != track?.isPlaying {
            ModuleManager.shared.module(PetModule.self)?.poke()
        }
        track = t
        updateAudioActivity(layout: false)
        if wasLive != showsLiveActivity { relayout(open: false) }
        // Có / hết bài khi đang hiện lời: notch đang mở cao / thấp theo.
        if hadLyrics != showsInlineLyrics { relayout(open: true) }
        lockScreen?.update()
    }

    /// Tạo / gỡ trình phát màn hình khoá theo tuỳ chọn. Tắt thì không nghe sự kiện khoá máy nào.
    private func syncLockScreen() {
        guard started, lockScreenStyle != .off else {
            lockScreen?.stop()
            lockScreen = nil
            return
        }
        if lockScreen == nil {
            let p = LockScreenPlayer(model: self)
            p.start()
            lockScreen = p
        }
        lockScreen?.update()
    }

    // MARK: Micro, camera

    /// Module Âm thanh báo tập app đang thu micro. App mới bắt đầu dùng thì hiện tên app vài giây (cánh notch, màu cam).
    func micAppsChanged(_ apps: Set<String>) {
        let started = apps.subtracting(micApps)
        let hadChip = showsPrivacyChip
        micApps = apps
        if hadChip != showsPrivacyChip { relayout(open: true) }
        guard privacyAlert, let first = started.sorted().first else { return }
        let name = NotchIcons.name(for: first) ?? first
        showHUD(NotchHUD(symbol: "mic.fill", text: L("\(name) dùng micro", "\(name) is using the mic"),
                         color: ZTheme.orange.light, wide: true), seconds: 3)
    }

    /// Theo dõi camera chỉ khi bật tuỳ chọn và module đang chạy.
    private func syncCamera() {
        guard started, privacyAlert else {
            camera?.stop()
            camera = nil
            cameraOn = false
            return
        }
        guard camera == nil else { return }
        let c = CameraWatcher()
        c.onChange = { [weak self] on in self?.cameraChanged(on) }
        c.start()   // lần đọc đầu chạy ở đây, lúc `camera` còn nil: chỉ ghi trạng thái, không báo
        camera = c
    }

    private func cameraChanged(_ on: Bool) {
        let was = cameraOn
        let hadChip = showsPrivacyChip
        cameraOn = on
        if hadChip != showsPrivacyChip { relayout(open: true) }
        // Lần đọc đầu lúc mở app (camera đã bật sẵn) không báo.
        guard on, !was, camera != nil, started else { return }
        showHUD(NotchHUD(symbol: "video.fill", text: L("Camera đang bật", "Camera is on"), color: ZTheme.green.light, wide: true),
                seconds: 3)
    }

    // MARK: Hẹn giờ

    private func timerFinished(_ f: NotchTimer.Finish) {
        ModuleManager.shared.module(PetModule.self)?.poke()
        NSSound(named: "Glass")?.play()
        let n = Pomodoro.sessionsPerSet
        switch f {
        case .timer(let total):
            showAlert(NotchAlert(symbol: "timer", tint: ZTheme.orange.light, title: L("Hết giờ", "Time's up"),
                                 value: TimerMath.duration(total),
                                 detail: L("Hẹn giờ trên notch đã xong.", "Your notch timer is done.")), seconds: 12)
        case .phase(.focus(let k), let next?):
            let mins = Pomodoro.minutes(next, focus: timer.focusMinutes, shortBreak: timer.breakMinutes)
            showAlert(NotchAlert(symbol: "cup.and.saucer.fill", tint: ZTheme.green.light,
                                 title: next == .longBreak ? L("Nghỉ dài \(mins) phút", "\(mins) min long break")
                                                           : L("Nghỉ \(mins) phút", "\(mins) min break"),
                                 value: "\(k)/\(n)",
                                 detail: L("Xong phiên tập trung. Đứng dậy, uống nước, nhìn ra xa.",
                                           "Focus session done. Stand up, drink some water, look away from the screen.")), seconds: 10)
        case .phase(_, .focus(let k)?):
            showAlert(NotchAlert(symbol: "timer", tint: ZTheme.orange.light, title: L("Tập trung", "Focus"),
                                 value: "\(k)/\(n)",
                                 detail: L("Hết giờ nghỉ, phiên \(k) bắt đầu (\(timer.focusMinutes) phút).",
                                           "Break's over, session \(k) starts (\(timer.focusMinutes) min).")), seconds: 10)
        case .phase(_, _):
            showAlert(NotchAlert(symbol: "checkmark.seal.fill", tint: ZTheme.green.light,
                                 title: L("Xong một vòng Pomodoro", "Pomodoro set done"),
                                 value: "\(timer.todaySessions)",
                                 detail: L("Hôm nay \(timer.todaySessions) phiên tập trung. Bấm Pomodoro để bắt đầu vòng mới.",
                                           "\(timer.todaySessions) focus sessions today. Start Pomodoro again for a new set.")), seconds: 12)
        }
    }

    // MARK: App đang phát âm thanh (họp, video không báo "Đang phát")

    /// Module Âm thanh báo tập app đang phát ra loa (theo sự kiện CoreAudio).
    func audioAppsChanged(_ active: Set<String>) {
        let now = Date().timeIntervalSince1970
        audioApps = Dictionary(uniqueKeysWithValues: active.map { ($0, audioApps[$0] ?? now) })
        updateAudioActivity()
    }

    private func updateAudioActivity(layout: Bool = true) {
        audioActivityWork?.cancel()
        audioActivityWork = nil
        let wasLive = showsLiveActivity
        let now = Date().timeIntervalSince1970
        let pick = AudioActivity.pick(audioApps, musicPlaying: track?.isPlaying == true, enabled: audioActivity, now: now)
        if audioActivityApp != pick.app { audioActivityApp = pick.app }
        // Phải phát đủ lâu mới hiện: hẹn xét lại đúng một lần (không lặp).
        if let at = pick.recheck {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.updateAudioActivity() } }
            audioActivityWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + max(at - now, 0.1), execute: w)
        }
        if layout && wasLive != showsLiveActivity { relayout(open: false) }
    }

    func playPause() {
        nowPlaying.send(.playPause)
        nowPlaying.togglePlayingOptimistic()
    }

    func nextTrack() { nowPlaying.send(.next) }

    /// Một nấc âm lượng từ cuộn chuột trên notch (xem `NotchSurface.scrolled`), hiện HUD như phím âm lượng.
    func stepVolume(up: Bool, fine: Bool) {
        if let hud = MediaKeyActions.volume(up ? .volumeUp : .volumeDown, fine: fine) { showHUD(hud, seconds: 1.6) }
    }

    /// Chuột giữa: phát / dừng bài đang phát.
    func middleClicked() {
        guard middleClickPlay, track != nil else { return }
        playPause()
    }

    var canSeek: Bool { nowPlaying.canSeek }
    func seek(to seconds: Double) { nowPlaying.seek(to: seconds) }
    func previousTrack() { nowPlaying.send(.previous) }

    func openPlayer() {
        guard let id = track?.bundleID, !id.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Nguồn điện

    private func startPower() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let m = Unmanaged<NotchModule>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { m.powerChanged() }
        }, ctx)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        powerSource = src
    }

    private func stopPower() {
        if let s = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes)
            CFRunLoopSourceInvalidate(s)
        }
        powerSource = nil
    }

    private func powerChanged() {
        let b = BatteryReader.snapshot()
        battery = b
        let external = b?.externalConnected ?? false
        if external, alert != nil { dismissAlert() }
        if chargingHUD, lastExternal == false, external, let b {
            showHUD(NotchHUD(symbol: "bolt.fill", text: "\(b.percent)%", color: ZTheme.green.light))
        }
        if lowBatteryAlert, !external, let b,
           LowBattery.crossed(from: lastPercent, to: b.percent, thresholds: LowBattery.thresholds(lowBatteryLevel)) != nil {
            showAlert(LowBattery.alert(percent: b.percent, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
        }
        lastExternal = external
        lastPercent = b?.percent
    }

    // MARK: Thẻ nhắc

    /// Thẻ nhắc thả xuống trên mọi notch đang thu gọn. Notch nào đang mở thì người dùng đã thấy, không thả.
    func showAlert(_ value: NotchAlert, seconds: Double = 7) {
        guard surfaces.contains(where: { !$0.open }) else { return }
        ModuleManager.shared.module(PetModule.self)?.poke()
        alert = value
        relayout(open: false)
        alertWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dismissAlert() } }
        alertWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func dismissAlert() {
        alertWork?.cancel()
        alertWork = nil
        guard alert != nil else { return }
        alert = nil
        relayout(open: false)
    }

    // MARK: Phím âm lượng / độ sáng

    /// Cài tap nếu đã có quyền Trợ năng. Chưa có: `prompt` thì xin quyền; tap tự cài khi quyền được cấp.
    private func startMediaKeys(prompt: Bool) {
        if keyTap == nil {
            let t = MediaKeyTap()
            t.onPress = { [weak self] key, fine in self?.mediaKey(key, fine: fine) ?? false }
            keyTap = t
        }
        if keyTap?.start() == true {
            mediaKeysActive = true
            stopAXObserver()
            return
        }
        if prompt { Permissions.shared.requestAccessibility() }
        guard axObserver == nil else { return }
        axObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // Thông báo đến trước khi TCC cập nhật xong.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated {
                    guard let self, self.mediaKeysHUD, self.keyTap?.isRunning == false else { return }
                    self.startMediaKeys(prompt: false)
                }
            }
        }
    }

    private func stopMediaKeys() {
        keyTap?.stop()
        keyTap = nil
        mediaKeysActive = false
        stopAXObserver()
    }

    private func stopAXObserver() {
        if let axObserver { DistributedNotificationCenter.default().removeObserver(axObserver) }
        axObserver = nil
    }


    /// Không có chỗ hiện HUD thì để macOS tự xử lý.
    private func mediaKey(_ key: MediaKeyEvent.Key, fine: Bool) -> Bool {
        guard !surfaces.isEmpty else { return false }
        let hud: NotchHUD?
        switch key {
        case .volumeUp, .volumeDown, .mute: hud = MediaKeyActions.volume(key, fine: fine)
        case .brightnessUp, .brightnessDown: hud = MediaKeyActions.brightness(key, fine: fine)
        }
        guard let hud else { return false }
        showHUD(hud, seconds: 1.6)
        return true
    }

    /// HUD hai bên mọi notch đang thu gọn (âm lượng, độ sáng, pin…).
    func showHUD(_ value: NotchHUD, seconds: Double = 2.5) {
        guard !surfaces.isEmpty else { return }
        // Bấm liền tay (âm lượng, độ sáng): chỉ đổi số, không chọc thú cưng mỗi lần.
        if hud?.level == nil || value.level == nil { ModuleManager.shared.module(PetModule.self)?.poke() }
        hud = value
        relayout(open: false)
        hudWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hud = nil
                self.relayout(open: false)
            }
        }
        hudWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    // MARK: Cài đặt

    func settingsView() -> AnyView {
        moduleForm {
            Section {
                Picker(L("Hiện trên màn hình", "Show on"), selection: Binding(get: { self.screenID }, set: { self.screenID = $0 })) {
                    Text(L("Tự động (màn có notch)", "Automatic (the screen with the notch)")).tag("")
                    Text(L("Mọi màn hình", "Every screen")).tag(Self.allScreens)
                    ForEach(Self.screenChoices) { s in Text(s.name).tag(s.id) }
                    if !screenID.isEmpty && screenID != Self.allScreens && !Self.screenChoices.contains(where: { $0.id == screenID }) {
                        Text(L("Màn đã chọn (đang rút ra)", "Chosen screen (unplugged)")).tag(screenID)
                    }
                }
                Text(L("Màn không có notch (màn ngoài, TV) thì hiện một notch giả ở giữa mép trên. Mọi màn hình: mỗi màn một notch, rê chuột vào màn nào thì mở ở màn đó.",
                       "Screens without a notch (external displays, TVs) get a virtual notch at the top center. Every screen: one notch per screen; it opens on the screen you hover."))
                    .font(.caption).foregroundStyle(.secondary)
                if surfaces.contains(where: { !$0.onHardwareNotch }) {
                    Toggle(L("Ẩn khi app khác đang toàn màn hình", "Hide while another app is full screen"),
                           isOn: Binding(get: { self.hideInFullScreen }, set: { self.hideInFullScreen = $0 }))
                }
                if screenID.isEmpty {
                    if Hardware.notchScreen == nil {
                        Text(L("Máy này không có notch. Bật tuỳ chọn dưới để hiện một notch giả ở giữa mép trên màn hình chính.",
                               "This Mac has no notch. Turn on the option below to show a virtual notch at the top center of the main screen."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Toggle(L("Hiện notch giả trên màn hình không có notch", "Show a virtual notch on screens without one"),
                           isOn: Binding(get: { self.showOnNonNotch }, set: { self.showOnNonNotch = $0 }))
                }
                Toggle(L("Hiện app đang phát nhạc cạnh notch", "Show the playing app beside the notch"),
                       isOn: Binding(get: { self.liveActivity }, set: { self.liveActivity = $0 }))
                Toggle(L("Hiện cả app đang phát âm thanh (họp Meet, Zoom, video)", "Also show apps playing sound (Meet, Zoom, videos)"),
                       isOn: Binding(get: { self.audioActivity }, set: { self.audioActivity = $0 }))
                    .disabled(!liveActivity)
                Text(ModuleManager.shared.module(AudioModule.self) == nil
                     ? L("Cần bật module Âm thanh: nó cho biết app nào đang phát ra loa.",
                         "Needs the Sound feature on: it knows which app is playing through the speakers.")
                     : L("Khi không có bài nào đang phát mà một app phát âm thanh liên tục vài giây (cuộc họp trên trình duyệt, Zoom, video không báo cho macOS), notch hiện icon app đó kèm sóng.",
                         "When nothing is playing but an app keeps making sound for a few seconds (a browser meeting, Zoom, a video that doesn't tell macOS), the notch shows that app's icon with the bars."))
                    .font(.caption).foregroundStyle(.secondary)
                Picker(L("Lúc thu gọn, notch phình ra", "When closed, the notch extends"),
                       selection: Binding(get: { self.wingsBothSides }, set: { self.wingsBothSides = $0 })) {
                    Text(L("Hai bên, cân giữa", "Both sides, centered")).tag(true)
                    Text(L("Chỉ bên trái", "Left side only")).tag(false)
                }
                if wingsBothSides {
                    Text(L("Bên phải notch là icon menu bar nên cánh phải sẽ che các icon sát notch. Giữ ⌘ rồi kéo icon nào cần thấy ra xa notch.",
                           "Menu bar icons sit right of the notch, so the right side covers the ones closest to it. Hold ⌘ and drag any icon you need away from the notch."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker(L("Mở notch", "Open the notch"),
                       selection: Binding(get: { self.openOnClick }, set: { self.openOnClick = $0 })) {
                    Text(L("Khi rê chuột vào", "On hover")).tag(false)
                    Text(L("Khi bấm vào", "On click")).tag(true)
                }
                if !openOnClick {
                    Picker(L("Chờ trước khi mở", "Delay before opening"),
                           selection: Binding(get: { self.hoverDelay }, set: { self.hoverDelay = $0 })) {
                        Text(L("Không chờ", "None")).tag(0.0)
                        Text("0,08 s").tag(0.08)
                        Text("0,2 s").tag(0.2)
                        Text("0,4 s").tag(0.4)
                    }
                }
                Toggle(L("Cuộn trên dải trên cùng để chỉnh âm lượng", "Scroll on the top strip to change the volume"),
                       isOn: Binding(get: { self.scrollVolume }, set: { self.scrollVolume = $0 }))
                Toggle(L("Bấm chuột giữa để phát / dừng", "Middle-click to play or pause"),
                       isOn: Binding(get: { self.middleClickPlay }, set: { self.middleClickPlay = $0 }))
                Toggle(L("Báo khi app dùng micro hoặc camera bật", "Show when an app uses the mic or the camera turns on"),
                       isOn: Binding(get: { self.privacyAlert }, set: { self.privacyAlert = $0 }))
                Text(ModuleManager.shared.module(AudioModule.self) == nil
                     ? L("Báo micro cần bật module Âm thanh (nó biết app nào đang thu âm). Camera thì luôn báo được, nhưng macOS không cho biết app nào đang dùng.",
                         "The mic alert needs the Sound feature on (it knows which app is recording). The camera alert always works, but macOS doesn't say which app uses it.")
                     : L("Hiện tên app vừa bắt đầu dùng micro, hoặc báo camera vừa bật. Khi notch mở, hàng trên có chấm micro / camera.",
                         "Shows the name of an app that starts using the mic, or that the camera turned on. With the notch open, the top row shows a mic / camera dot."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Âm lượng, độ sáng", "Volume and brightness")) {
                Toggle(L("Hiện trên notch thay HUD của macOS", "Show on the notch instead of the macOS HUD"),
                       isOn: Binding(get: { self.mediaKeysHUD }, set: { self.mediaKeysHUD = $0 }))
                if mediaKeysHUD && !mediaKeysActive {
                    HStack {
                        Label(L("Cần quyền Trợ năng để nhận phím", "Needs Accessibility to receive the keys"),
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button(L("Cấp quyền", "Grant")) { Permissions.shared.requestAccessibility() }
                    }
                    .font(.callout)
                }
                Text(L("zMac chỉ nhận phím âm lượng và độ sáng, phím chữ không đi qua zMac. Phím độ sáng chỉnh màn hình đang có con trỏ chuột, kể cả màn ngoài (DDC hoặc làm tối bằng phần mềm). Giữ ⇧⌥ để chỉnh từng nấc nhỏ. Loa không có âm lượng phần cứng (TV qua HDMI) thì chỉnh bằng điều khiển của loa.",
                       "zMac only receives the volume and brightness keys; your typing never passes through it. Brightness keys adjust the screen under the pointer, external ones too (DDC or software dimming). Hold ⇧⌥ for fine steps. Outputs without hardware volume (a TV over HDMI) are set with their own remote."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Pin", "Battery")) {
                Toggle(L("Báo pin khi cắm sạc", "Show battery when plugging in"),
                       isOn: Binding(get: { self.chargingHUD }, set: { self.chargingHUD = $0 }))
                Toggle(L("Cảnh báo pin yếu", "Low battery warning"),
                       isOn: Binding(get: { self.lowBatteryAlert }, set: { self.lowBatteryAlert = $0 }))
                if lowBatteryAlert {
                    Picker(L("Báo lần đầu khi còn", "First warning at"),
                           selection: Binding(get: { self.lowBatteryLevel }, set: { self.lowBatteryLevel = $0 })) {
                        ForEach([30, 20, 15, 10], id: \.self) { Text("\($0)%").tag($0) }
                    }
                    Text(L("Sau đó báo thêm ở 10% và 5%. Chỉ báo khi đang dùng pin, cắm sạc là thẻ tự đóng.",
                           "Then again at 10% and 5%. Only on battery; plugging in dismisses it."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(L("Kệ file", "File shelf")) {
                LabeledContent(L("Đang để", "Holding"), value: "\(shelf.count) file")
                Button(L("Xoá kệ", "Clear shelf")) { self.clearShelf() }
                    .disabled(shelf.isEmpty)
                Text(L("Kéo file vào notch để để tạm, rồi kéo ra nơi khác khi cần. Kệ chỉ giữ đường dẫn, không chép file.",
                       "Drag files onto the notch to park them, then drag them out where you need them. The shelf only keeps paths, it never copies files."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Nhạc", "Music")) {
                Text(L("Đọc bài đang phát và ảnh bìa từ mọi trình phát, kể cả trình duyệt, qua một tiến trình nhỏ (khoảng 6 MB) chỉ chạy khi bật Notch. Nút phát, chuyển bài gửi thẳng tới trình phát đó.",
                       "Reads what's playing, with album art, from any player including browsers, through a small process (about 6 MB) that only runs while Notch is on. Play and skip go straight to that player."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Lời bài hát dưới trình phát", "Lyrics under the player"),
                       isOn: Binding(get: { self.lyricsEnabled }, set: { self.lyricsEnabled = $0 }))
                Text(L("Lời lấy từ lrclib.net (miễn phí, mã nguồn mở). zMac chỉ gửi tên bài, ca sĩ, album và độ dài, và chỉ khi mở notch ở tab Nhạc. Bài có lời thì hiện dòng đang hát chạy theo nhạc, không có thì báo không tìm thấy.",
                       "Lyrics come from lrclib.net (free and open source). zMac only sends the title, artist, album and length, and only when you open the notch on the Music tab. Songs with lyrics show the current line in time with the music; otherwise you'll see that none were found."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Ảnh bìa Spotify từ mạng", "Spotify album art from the network"),
                       isOn: Binding(get: { self.spotifyArtwork }, set: { self.spotifyArtwork = $0 }))
                Text(L("Khi macOS còn giữ trình phát khác (ví dụ một tab trình duyệt đã dừng) trong lúc Spotify đang phát, notch không nhận được ảnh bìa từ macOS. Bật mục này thì zMac hỏi Spotify địa chỉ ảnh và tải ảnh từ i.scdn.co, máy chủ ảnh của Spotify. Tắt thì hiện icon Spotify.",
                       "When macOS is still holding on to another player (say, a paused browser tab) while Spotify plays, the notch gets no album art from macOS. Turn this on and zMac asks Spotify for the art link and downloads it from i.scdn.co, Spotify's image server. Off shows the Spotify icon."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            lockScreenSettings
        }
    }
}

/// Chọn app đang phát âm thanh để hiện lúc thu gọn (hàm thuần, có test).
enum AudioActivity {
    /// Phát liên tục ít nhất chừng này giây mới hiện: tiếng "ting" thông báo không làm notch nháy.
    static let hold: Double = 3
    /// Đã có phần "Đang phát" lo (kể cả lúc tạm dừng mà vẫn giữ luồng âm thanh).
    static let ignored: Set<String> = ["com.spotify.client", "com.apple.Music"]

    /// app: app phát lâu nhất đã đủ `hold` giây. recheck: lúc xét lại nếu có app chưa đủ lâu.
    static func pick(_ apps: [String: Double], musicPlaying: Bool, enabled: Bool, now: Double)
        -> (app: String?, recheck: Double?) {
        guard enabled, !musicPlaying else { return (nil, nil) }
        let candidates = apps.filter { !ignored.contains($0.key) }
        let ready = candidates.filter { now - $0.value >= hold }
        if let first = ready.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) { return (first.key, nil) }
        return (nil, candidates.values.min().map { $0 + hold })
    }
}

struct NotchHUD: Equatable {
    var symbol: String
    var text: String
    var color: Color
    /// 0...1: vẽ thêm thanh mức (âm lượng, độ sáng).
    var level: Double?
    /// Chữ dài hơn số % (vd "Chỉnh trên TV"): cánh rộng như HUD có thanh mức.
    var wide = false

    var usesWideWings: Bool { level != nil || wide }
}

/// Thẻ nhắc thả xuống dưới notch.
struct NotchAlert: Equatable {
    var symbol: String
    var tint: Color
    var title: String
    /// Phần nổi bật cạnh tiêu đề ("10%").
    var value: String
    var detail: String
    /// Thẻ tin TeamLink: mở notch thì vào thẳng cuộc trò chuyện `teamPeer` (nil = cả team).
    var opensTeam = false
    var teamPeer: String?
}

/// Cảnh báo pin yếu (hàm thuần, có test).
enum LowBattery {
    /// Mốc báo: mốc người dùng chọn, rồi 10% và 5%.
    static func thresholds(_ level: Int) -> [Int] {
        Set([level, 10, 5].filter { $0 > 0 && $0 <= max(level, 5) }).sorted(by: >)
    }

    /// Mốc vừa tụt qua (pin giảm từ trên mốc xuống bằng / dưới mốc). nil = không báo.
    static func crossed(from old: Int?, to new: Int, thresholds: [Int]) -> Int? {
        guard let old, new < old else { return nil }
        return thresholds.filter { new <= $0 && old > $0 }.min()
    }

    @MainActor static func alert(percent: Int, lowPower: Bool) -> NotchAlert {
        NotchAlert(symbol: percent <= 10 ? "battery.0percent" : "battery.25percent", tint: Color(hex: 0xFF5F57),
                   title: L("Pin yếu", "Low battery"), value: "\(percent)%",
                   detail: lowPower ? L("Đã bật Chế độ nguồn điện thấp. Cắm sạc sớm nhé.", "Low Power Mode is on. Plug in soon.")
                                    : L("Bật Chế độ nguồn điện thấp hoặc cắm sạc.", "Turn on Low Power Mode or plug in."))
    }
}

// MARK: - Panel và view chứa

final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }

    /// Chỉ true khi đang mở khung chat TeamLink. Bấm nút không lấy bàn phím, chỉ bấm vào ô nhập mới lấy.
    var allowsKey: (() -> Bool)?
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { allowsKey?() ?? false }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        let f = onResignKey
        DispatchQueue.main.async { f?() }
    }
}

/// Gốc toạ độ ở góc trên: canvas SwiftUI luôn bám mép trên cửa sổ.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// NSHostingView kèm một tracking area riêng để biết chuột vào / ra notch.
final class NotchHostingView: NSHostingView<NotchRootView> {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    var onMouseDown: (() -> Void)?
    /// Cuộn: (sự kiện, khoảng cách từ con trỏ tới mép trên cửa sổ). true = đã xử lý, không chuyển cho SwiftUI.
    var onScroll: ((NSEvent, CGFloat) -> Bool)?
    var onMiddleClick: (() -> Void)?
    private var area: NSTrackingArea?

    // Báo cú bấm rồi vẫn chuyển cho SwiftUI, để nút trong notch đang mở vẫn bấm được.
    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let fromTop = (window?.frame.height ?? 0) - event.locationInWindow.y
        if onScroll?(event, fromTop) == true { return }
        super.scrollWheel(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onMiddleClick?()
            return
        }
        super.otherMouseDown(with: event)
    }

    required init(rootView: NotchRootView) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshTracking()
    }

    /// Tạo lại tracking area theo bounds hiện tại. Chuột đang ở trong thì báo trước (assumeInside)
    /// để lần ra sau đó vẫn sinh mouseExited.
    func refreshTracking() {
        if let area { removeTrackingArea(area) }
        // inVisibleRect: canvas rộng hơn cửa sổ, chỉ theo dõi phần thấy được.
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if let w = window, w.frame.contains(NSEvent.mouseLocation) { opts.insert(.assumeInside) }
        let a = NSTrackingArea(rect: .zero, options: opts, owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    // SwiftUI cũng có tracking area riêng (hover nút): chỉ phản ứng với area của mình.
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === area { onEnter?() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === area { onExit?() }
    }
}

#if DEBUG
extension NotchModule {
    /// Chỉ cho `--render-ui`: dựng trạng thái notch với một bài mẫu, không mở panel thật.
    /// `hardware`: notch thật hay notch giả (màn không có notch).
    func preview(open: Bool, track: NowPlayingTrack?, hud: NotchHUD?, alert: NotchAlert? = nil,
                 notch: CGSize = CGSize(width: 185, height: 32), hardware: Bool = true) {
        self.track = track
        self.hud = hud
        self.alert = alert
        previewSurface.preview(open: open, notch: notch, hardware: hardware)
    }

    func previewBattery(_ b: BatterySnapshot?) { battery = b }

    /// Chip micro / camera trên hàng trên lúc mở.
    func previewPrivacy(mic: Set<String>, camera: Bool) {
        micApps = mic
        cameraOn = camera
    }

    /// Notch xem trước (không có panel) để vẽ `NotchRootView` ra ảnh.
    var previewSurface: NotchSurface {
        if let s = previewStore { return s }
        let s = NotchSurface(module: self, place: NotchPlacement(screenID: "preview", screenFrame: .zero, midX: 0, top: 0,
                                                                  width: 185, height: 32, hardware: true))
        previewStore = s
        return s
    }
}
#endif
