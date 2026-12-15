import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Vị trí notch trên một màn hình.
struct NotchPlacement {
    var screenID: String
    var screenFrame: NSRect
    var midX, top, width, height: CGFloat
    /// Có notch thật (camera) ở đó.
    var hardware: Bool
}

/// Notch trên một màn hình: cửa sổ, kích thước, mở / thu, rê chuột. Mỗi màn hiện notch có một cái.
/// Nội dung (nhạc, HUD, thẻ nhắc, kệ, Claude…) dùng chung ở `NotchModule`; view đọc qua dynamicMemberLookup nên vẫn
/// viết `model.track`, `model.tab = …` như với module.
/// - Lúc thu gọn: một panel đúng bằng hình, chỉ có NSTrackingArea. Không global mouse monitor, không timer.
/// - Cửa sổ không đối xứng quanh notch: SwiftUI vẽ trên một "canvas" luôn căn giữa notch (NSHostingView đặt trong một
///   view chứa), cửa sổ chỉ là khung cắt. Đổi khung cửa sổ không làm hình nhảy.
/// - Rê chuột vào: phóng cửa sổ ra kích thước mở ngay (trong suốt) rồi animate hình đen trong SwiftUI. Thu lại: animate
///   hình nhỏ lại rồi mới thu cửa sổ. Cây view lúc mở bị gỡ khỏi view tree khi thu gọn.
@MainActor @Observable @dynamicMemberLookup
final class NotchSurface {
    unowned let module: NotchModule
    let screenID: String
    let screenFrame: NSRect

    private(set) var notchWidth: CGFloat
    private(set) var notchHeight: CGFloat
    /// Màn này có notch thật (camera).
    private(set) var onHardwareNotch: Bool

    /// Trạng thái logic: đang mở hay không.
    private(set) var open = false
    /// Trạng thái view: đổi trong withAnimation để nội dung và hình animate cùng nhau.
    private(set) var contentOpen = false
    private(set) var shapeSize: CGSize = .zero
    /// Tâm hình lệch so với tâm notch (âm = sang trái).
    private(set) var shapeOffset: CGFloat = 0
    private(set) var dropTargeted = false

    @ObservationIgnored private var panel: NotchPanel?
    @ObservationIgnored private var host: NotchHostingView?
    /// Tâm ngang của notch và mép trên màn hình (toạ độ Cocoa toàn cục).
    @ObservationIgnored private var anchor: CGPoint
    @ObservationIgnored private var expandWork: DispatchWorkItem?
    @ObservationIgnored private var collapseWork: DispatchWorkItem?
    @ObservationIgnored private var resizeWork: DispatchWorkItem?
    /// Cuộn trackpad cộng dồn tới đủ một nấc âm lượng.
    @ObservationIgnored private var scrollAccum: CGFloat = 0

    init(module: NotchModule, place: NotchPlacement) {
        self.module = module
        screenID = place.screenID
        screenFrame = place.screenFrame
        notchWidth = place.width
        notchHeight = place.height
        onHardwareNotch = place.hardware
        anchor = CGPoint(x: place.midX, y: place.top)
    }

    subscript<T>(dynamicMember kp: KeyPath<NotchModule, T>) -> T { module[keyPath: kp] }

    subscript<T>(dynamicMember kp: ReferenceWritableKeyPath<NotchModule, T>) -> T {
        get { module[keyPath: kp] }
        set { module[keyPath: kp] = newValue }
    }

    // MARK: Kích thước

    var wingWidth: CGFloat { notchHeight + 14 }
    /// Bên trái đủ chỗ cho cả hai thứ (ảnh bìa + sóng nhạc, hoặc icon + chữ HUD).
    var leftWingWidth: CGFloat { 2 * wingWidth - 14 }
    var petWingWidth: CGFloat { notchHeight + 20 }
    /// Cánh hẹn giờ: vòng đếm ngược và "25m".
    var timerWingWidth: CGFloat { notchHeight + 36 }
    /// HUD có thanh mức (âm lượng, độ sáng): bên phải đủ chỗ cho thanh (44) và "100%" (to theo chiều cao notch).
    var levelWingWidth: CGFloat { (notchHeight * 2 + 40).rounded() }

    /// Phần phình ra hai bên notch lúc thu gọn.
    var collapsedExtents: (left: CGFloat, right: CGFloat) {
        let m = module
        if let hud = m.hud {
            if hud.usesWideWings { return m.wingsBothSides ? (levelWingWidth, levelWingWidth) : (levelWingWidth + 40, 0) }
            return m.wingsBothSides ? (wingWidth, wingWidth) : (leftWingWidth, 0)
        }
        if m.wingsBothSides {
            // Đối xứng quanh notch: hai cánh luôn bằng nhau.
            guard m.showsLiveActivity || m.showsPet || m.showsTimer else { return (0, 0) }
            let w = m.showsTimer ? timerWingWidth : (m.showsPet ? petWingWidth : wingWidth)
            return (w, w)
        }
        // Chỉ bên trái: hẹn giờ thay chỗ nhạc.
        if m.showsTimer { return (timerWingWidth, 0) }
        if m.showsLiveActivity { return (leftWingWidth, 0) }
        return m.showsPet ? (petWingWidth, 0) : (0, 0)
    }

    var collapsedSize: CGSize {
        if module.alert != nil { return alertSize }
        let e = collapsedExtents
        return CGSize(width: notchWidth + e.left + e.right, height: notchHeight)
    }

    var collapsedOffset: CGFloat {
        if module.alert != nil { return 0 }
        let e = collapsedExtents
        return (e.right - e.left) / 2
    }

    /// Thẻ nhắc thả xuống: rộng hơn notch một chút, cao thêm một hàng.
    var alertSize: CGSize { CGSize(width: max(notchWidth + 190, 380), height: notchHeight + 62) }

    /// Chiều cao phần nội dung lúc mở, chung cho mọi tab (trình phát có lời, lưới cả tháng, Pomodoro đều vừa).
    static let openContentHeight: CGFloat = 176

    /// Cỡ notch lúc mở dùng chung cho mọi tab: chuyển tab không co giãn. Ngang đủ cho tab cần nhiều nhất (Điều khiển,
    /// Lịch) và hàng trên; chỉ thẻ Claude có câu hỏi / kế hoạch dài mới cao thêm.
    var expandedSize: CGSize {
        let m = module
        // Hàng trên chia hai bên camera: mỗi bên phải đủ chỗ cho bên nhiều thứ hơn.
        let header = notchWidth + 2 * headerSide
        let width = max(680, notchWidth + 460, header)
        // 8 trên + 16 dưới (padding của NotchExpandedView).
        let base = notchHeight + 24 + Self.openContentHeight
        let claude = m.claudeExtraHeight > 0 ? notchHeight + 150 + m.claudeExtraHeight : 0
        return CGSize(width: width, height: max(base, claude))
    }

    /// Chỗ cần cho mỗi bên camera ở hàng trên lúc mở (ước lượng theo thứ đang hiện, đo từ ảnh `--render-ui`):
    /// trái là tab (chỉ icon) và chấm micro / camera; phải là hạn mức Claude, pin thiết bị,
    /// giữ máy thức, pin máy.
    private var headerSide: CGFloat {
        let m = module
        let mm = ModuleManager.shared
        let tabs = 5 + (m.calendar != nil ? 1 : 0) + (mm.module(PetModule.self) != nil ? 1 : 0) + (m.team != nil ? 1 : 0)
        var left = 22 + CGFloat(tabs) * 27   // tab chỉ có icon: 5 + icon + 5, cách nhau 2
        if m.showsPrivacyChip { left += 12 + CGFloat(1 + min(m.micApps.count, 2)) * 18 + (m.cameraOn ? 18 : 0) }
        var right: CGFloat = 22 + (m.showsClaudeUsage ? 26 : 56)   // pin máy: có hạn mức Claude thì chỉ còn icon
        if m.showsClaudeUsage { right += 142 }
        if let dev = mm.module(DevicesModule.self), dev.showInNotch { right += CGFloat(min(dev.devices.count, 4)) * 52 }
        if mm.module(KeepAwakeModule.self) != nil { right += 26 }
        return max(left, right)
    }

    /// Vùng SwiftUI vẽ: đối xứng quanh notch, đủ chứa mọi trạng thái.
    private var canvasSize: CGSize {
        let side = max((expandedSize.width - notchWidth) / 2, leftWingWidth, levelWingWidth + 40, (alertSize.width - notchWidth) / 2,
                       (collapsedSize.width - notchWidth) / 2 + abs(collapsedOffset))
        return CGSize(width: notchWidth + 2 * side, height: max(expandedSize.height, notchHeight))
    }

    /// Khoảng ngang của hình so với tâm notch.
    private struct Span: Equatable {
        var minX: CGFloat
        var maxX: CGFloat
        var height: CGFloat

        init(size: CGSize, offset: CGFloat) {
            minX = offset - size.width / 2
            maxX = offset + size.width / 2
            height = size.height
        }

        func union(_ o: Span) -> Span {
            var u = self
            u.minX = min(minX, o.minX)
            u.maxX = max(maxX, o.maxX)
            u.height = max(height, o.height)
            return u
        }
    }

    // MARK: Cửa sổ

    /// Tạo panel và hiện ở kích thước thu gọn.
    func show() {
        let p = NotchPanel()
        // Chỉ nhận bàn phím khi đang mở khung chat TeamLink, và chỉ khi bấm vào ô nhập (becomesKeyOnlyIfNeeded).
        p.allowsKey = { [weak self] in self?.acceptsKeyboard == true }
        p.onResignKey = { [weak self] in self?.keyResigned() }
        let h = NotchHostingView(rootView: NotchRootView(model: self))
        h.sizingOptions = []   // không để SwiftUI tự đổi kích thước cửa sổ
        h.onEnter = { [weak self] in self?.mouseEntered() }
        h.onExit = { [weak self] in self?.mouseExited() }
        h.onMouseDown = { [weak self] in self?.clicked() }
        h.onScroll = { [weak self] e, fromTop in self?.scrolled(e, fromTop: fromTop) ?? false }
        h.onMiddleClick = { [weak self] in self?.module.middleClicked() }
        let c = FlippedView()
        c.addSubview(h)
        p.contentView = c
        panel = p
        host = h
        applyCollectionBehavior()
        shapeSize = collapsedSize
        shapeOffset = collapsedOffset
        setWindow(Span(size: shapeSize, offset: shapeOffset))
        p.orderFrontRegardless()
    }

    func close() {
        for w in [expandWork, collapseWork, resizeWork] { w?.cancel() }
        expandWork = nil; collapseWork = nil; resizeWork = nil
        module.controls.hide(on: self)
        module.activity.hide(on: self)
        panel?.orderOut(nil)
        panel?.contentView = nil   // cắt vòng tham chiếu view -> surface
        panel?.close()
        panel = nil
        host = nil
    }

    /// Bỏ fullScreenAuxiliary thì macOS không vẽ panel lên Space của app toàn màn hình: tự ẩn, không cần theo dõi gì.
    /// Màn có notch thì macOS luôn chừa dải đen quanh camera, notch không che gì nên vẫn hiện.
    func applyCollectionBehavior() {
        guard let panel else { return }
        var b: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if onHardwareNotch || !module.hideInFullScreen { b.insert(.fullScreenAuxiliary) }
        if panel.collectionBehavior != b { panel.collectionBehavior = b }
    }

    /// Đặt khung cửa sổ, rồi dời canvas để tâm canvas luôn trùng tâm notch trên màn hình.
    private func setWindow(_ span: Span) {
        guard let panel, let host, span.maxX > span.minX, span.height > 0 else { return }
        let minX = (anchor.x + span.minX).rounded()
        let f = NSRect(x: minX, y: anchor.y - span.height, width: (anchor.x + span.maxX).rounded() - minX, height: span.height)
        let canvas = canvasSize
        let hostFrame = NSRect(x: (anchor.x - canvas.width / 2).rounded() - f.minX, y: 0, width: canvas.width, height: canvas.height)
        if host.frame != hostFrame { host.frame = hostFrame }
        if panel.frame != f { panel.setFrame(f, display: true) }
        host.refreshTracking()
    }

    /// Đổi kích thước: cửa sổ nới ra ngay (đủ chứa cả cũ lẫn mới), hình animate, xong mới thu cửa sổ về đúng cỡ.
    func updateLayout(animated: Bool = true) {
        guard panel != nil else { return }
        let target = open ? expandedSize : collapsedSize
        let targetOffset = open ? 0 : collapsedOffset
        // Không đổi gì (vd thứ khác trên notch đổi mà hình giữ nguyên): khỏi đặt lại cửa sổ.
        if target == shapeSize, targetOffset == shapeOffset, contentOpen == open { return }
        let next = Span(size: target, offset: targetOffset)
        let union = Span(size: shapeSize, offset: shapeOffset).union(next)
        resizeWork?.cancel()
        setWindow(union)
        let isOpen = open
        let apply = {
            self.shapeSize = target
            self.shapeOffset = targetOffset
            self.contentOpen = isOpen
        }
        if animated {
            withAnimation(isOpen ? .spring(response: 0.36, dampingFraction: 0.82) : .easeInOut(duration: 0.22), apply)
        } else {
            apply()
        }
        if union != next {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.setWindow(next) } }
            resizeWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? 0.4 : 0), execute: w)
        }
    }

    // MARK: Rê chuột

    /// Chế độ bấm để mở: bấm vào notch đang thu gọn thì mở.
    private func clicked() {
        guard module.openOnClick, !open else { return }
        collapseWork?.cancel()
        collapseWork = nil
        setOpen(true)
    }

    private func mouseEntered() {
        collapseWork?.cancel()
        collapseWork = nil
        guard !open, !module.openOnClick else { return }
        expandWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.setOpen(true) } }
        expandWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(module.hoverDelay, 0), execute: w)
    }

    private func mouseExited() {
        expandWork?.cancel()
        expandWork = nil
        if open { scheduleCollapse() }
    }

    func scheduleCollapse(after delay: Double = 0.3) {
        collapseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.collapseIfIdle() } }
        collapseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func collapseIfIdle() {
        guard open, let panel, !module.claudeAttention, !module.holdsOpen else { return }
        // Đang gõ trong khung chat: giữ mở tới khi bấm ra ngoài hoặc Esc.
        if panel.isKeyWindow { return }
        // Đang giữ chuột (kéo file ra / vào): chờ thả xong. Chỉ chạy khi đang mở, không phải lúc rảnh.
        if NSEvent.pressedMouseButtons & 1 != 0 || dropTargeted {
            scheduleCollapse(after: 0.3)
            return
        }
        // Chuột vẫn trong panel (vd vừa thả file): chờ mouseExited.
        if panel.frame.contains(NSEvent.mouseLocation) {
            host?.refreshTracking()
            return
        }
        setOpen(false)
    }

    func setOpen(_ value: Bool) {
        guard open != value, panel != nil else { return }
        open = value
        if value { module.surfaceOpened(self) } else { releaseKey(); module.controls.hide(on: self); module.activity.hide(on: self) }
        updateLayout()
    }

    /// Mở từ nơi khác (bảng menu bar, thẻ Claude): giữ mở; chuột không vào notch thì `collapseAfter` giây sau tự thu.
    func openFromElsewhere(collapseAfter: Double? = nil) {
        expandWork?.cancel()
        collapseWork?.cancel()
        collapseWork = nil
        setOpen(true)
        if let collapseAfter, let panel, !panel.frame.contains(NSEvent.mouseLocation) { scheduleCollapse(after: collapseAfter) }
    }

    // MARK: Bàn phím (khung chat TeamLink)

    /// Đang nhìn khung chat TeamLink trên notch này.
    var isShowingTeam: Bool { open && module.showsTeam }

    /// Panel được nhận bàn phím: khung chat TeamLink, ô mật khẩu Wi-Fi của tab Điều khiển, ô Thêm nhanh của tab Lịch.
    /// Chỉ thành key khi bấm vào ô nhập (becomesKeyOnlyIfNeeded).
    var acceptsKeyboard: Bool {
        isShowingTeam || (open && module.tab == .controls && module.controls.wifiPage?.passwordFor != nil)
            || (open && module.tab == .calendar && module.calendar != nil)
    }

    /// Lấy bàn phím ngay (ô mật khẩu Wi-Fi vừa hiện). Panel không kích hoạt app, chỉ thành key window.
    func takeKey() {
        guard let panel, panel.canBecomeKey, !panel.isKeyWindow else { return }
        panel.makeKey()
    }

    /// Bấm ra ngoài (app khác nhận bàn phím): thu notch nếu chuột không còn trên đó.
    private func keyResigned() {
        guard open, let panel, !panel.frame.contains(NSEvent.mouseLocation) else { return }
        scheduleCollapse(after: 0.2)
    }

    /// Esc trong ô nhập: trả bàn phím cho app đang dùng, chuột ở ngoài thì thu notch.
    func dismissTeamKeyboard() {
        releaseKey()
        guard open, let panel, !panel.frame.contains(NSEvent.mouseLocation) else { return }
        setOpen(false)
    }

    /// Trả bàn phím về app đang dùng. Panel không kích hoạt app nên chỉ cần rời khỏi màn hình một nhịp.
    func releaseKey() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    // MARK: Kéo thả file

    func setDropTargeted(_ value: Bool) {
        guard dropTargeted != value else { return }
        dropTargeted = value
        if value {
            collapseWork?.cancel()
            module.tab = .shelf
            setOpen(true)
        } else if open {
            scheduleCollapse(after: 0.5)
        }
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool { module.handleDrop(providers) }

    // MARK: Cuộn, chuyển tiếp thao tác của view

    /// Cuộn trên dải trên cùng (`fromTop` = khoảng cách tới mép trên cửa sổ): chỉnh âm lượng loa và hiện HUD.
    /// Phần dưới của notch đang mở thì để SwiftUI cuộn (lời bài, chat). Trackpad: mỗi 5 điểm một nấc nhỏ (1/64), bỏ
    /// phần quán tính; con lăn chuột: mỗi nấc lăn một nấc thường (1/16). Trả false nếu không xử lý.
    func scrolled(_ e: NSEvent, fromTop: CGFloat) -> Bool {
        guard module.scrollVolume, !open || fromTop <= notchHeight else { return false }
        if e.phase == .began { scrollAccum = 0 }
        guard e.momentumPhase.isEmpty else { return true }
        // Kéo lên / lăn ra xa = to lên, bất kể có bật cuộn tự nhiên hay không.
        let dy = e.isDirectionInvertedFromDevice ? -e.scrollingDeltaY : e.scrollingDeltaY
        guard e.hasPreciseScrollingDeltas else {
            if dy != 0 { module.stepVolume(up: dy > 0, fine: false) }
            return true
        }
        scrollAccum += dy
        while abs(scrollAccum) >= 5 {
            let up = scrollAccum > 0
            scrollAccum += up ? -5 : 5
            module.stepVolume(up: up, fine: true)
        }
        return true
    }

    func playPause() { module.playPause() }
    func nextTrack() { module.nextTrack() }
    func previousTrack() { module.previousTrack() }
    func seek(to seconds: Double) { module.seek(to: seconds) }
    func openPlayer() { module.openPlayer() }
    func removeFromShelf(_ url: URL) { module.removeFromShelf(url) }
    func clearShelf() { module.clearShelf() }
    func airDropShelf() { module.airDropShelf() }

    #if DEBUG
    /// Chỉ cho `--render-ui`: dựng trạng thái notch mà không mở panel thật.
    func preview(open: Bool, notch: CGSize, hardware: Bool) {
        notchWidth = notch.width
        notchHeight = notch.height
        onHardwareNotch = hardware
        self.open = open
        contentOpen = open
        shapeSize = open ? expandedSize : collapsedSize
        shapeOffset = open ? 0 : collapsedOffset
    }
    #endif
}
