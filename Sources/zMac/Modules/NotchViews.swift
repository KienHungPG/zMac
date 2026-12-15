import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZMacShared

// Giao diện notch. Lúc thu gọn chỉ còn hình đen (và cánh hai bên nếu có HUD / nhạc);
// cây view lúc mở nằm trong nhánh `if contentOpen` nên bị gỡ hẳn khi thu lại.

/// Mép trên phẳng với hai "tai" cong vào, đáy bo tròn như notch thật.
struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = min(top, r.width / 4), b = min(bottom, r.height / 2, (r.width - 2 * t) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct NotchRootView: View {
    let model: NotchSurface

    var body: some View {
        let size = model.shapeSize
        let open = model.contentOpen
        let card = open || model.alert != nil
        let shape = NotchShape(top: card ? 12 : 6, bottom: open ? 24 : (card ? 20 : 10))
        ZStack(alignment: .top) {
            shape.fill(Color.black)
                .frame(width: size.width, height: size.height)
            content
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(shape)
        }
        .offset(x: model.shapeOffset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDrop(of: [UTType.fileURL], isTargeted: Binding(get: { model.dropTargeted },
                                                         set: { model.setDropTargeted($0) })) { providers in
            model.handleDrop(providers)
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        if model.contentOpen {
            // Nội dung đặt ở kích thước cuối, hình animate thì chỉ cắt bớt: không layout lại chữ mỗi khung hình.
            NotchExpandedView(model: model)
                .frame(width: model.expandedSize.width, height: model.expandedSize.height)
                .transition(.opacity)
        } else if let alert = model.alert {
            NotchAlertView(model: model, alert: alert)
                .frame(width: model.alertSize.width, height: model.alertSize.height)
                .transition(.opacity)
        } else if let hud = model.hud, hud.usesWideWings {
            NotchLevelHUD(model: model, hud: hud)
                .transition(.opacity)
        } else if let hud = model.hud {
            NotchWings(model: model) {
                Image(systemName: hud.symbol)
                    .font(.system(size: model.notchHeight * 0.42, weight: .semibold))
                    .foregroundStyle(hud.color)
            } right: {
                Text(hud.text)
                    .font(.system(size: model.notchHeight * 0.36, weight: .bold).monospacedDigit())
                    .foregroundStyle(hud.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .transition(.opacity)
        } else if model.wingsBothSides && (model.showsPet || model.showsLiveActivity || model.showsTimer) {
            // Hai bên, cân giữa: trái là nhạc (ảnh bìa, thêm sóng nhạc nếu bên phải bận), phải là hẹn giờ / thú cưng.
            let e = model.collapsedExtents
            let h = model.notchHeight
            let rightBusy = model.showsPet || model.showsTimer
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    if model.showsLiveActivity, let track = model.liveTrack {
                        NotchArtwork(track: track, size: h * 0.62, corner: 6)
                        if rightBusy { NotchWaveform(track: track, height: h * 0.8) }
                    }
                }
                .padding(.leading, rightBusy ? 12 : 0)
                .frame(width: e.left, height: h)
                Color.clear.frame(width: model.notchWidth)
                Group {
                    if model.showsTimer {
                        TimerWing(timer: model.timer, height: h).padding(.trailing, 8)
                    } else if model.showsPet, let pet = model.pet {
                        // Chừa góc bo của notch bên phải.
                        PetWingView(pet: pet, height: h, musicPlaying: model.track?.isPlaying == true).padding(.trailing, 8)
                    } else if let track = model.liveTrack {
                        NotchWaveform(track: track, height: h)
                    }
                }
                .frame(width: e.right, height: h)
            }
            .transition(.opacity)
        } else if model.showsTimer {
            // Chỉ bên trái: hẹn giờ nằm cạnh notch, thay chỗ nhạc.
            HStack(spacing: 0) {
                TimerWing(timer: model.timer, height: model.notchHeight)
                    .padding(.leading, 8)
                    .frame(width: model.timerWingWidth, height: model.notchHeight)
                Color.clear.frame(width: model.notchWidth)
            }
            .transition(.opacity)
        } else if model.showsPet, let pet = model.pet {
            HStack(spacing: 0) {
                // Chừa góc bo của notch bên trái.
                PetWingView(pet: pet, height: model.notchHeight)
                    .padding(.leading, 8)
                    .frame(width: model.petWingWidth, height: model.notchHeight)
                Color.clear.frame(width: model.notchWidth)
            }
            .transition(.opacity)
        } else if model.showsLiveActivity, let track = model.liveTrack {
            NotchWings(model: model) {
                NotchArtwork(track: track, size: model.notchHeight * 0.62, corner: 6)
            } right: {
                NotchWaveform(track: track, height: model.notchHeight)
            }
            .transition(.opacity)
        }
    }
}

/// Âm lượng / độ sáng: icon bên trái, thanh mức và số % bên phải (chỉ bên trái thì cả ba nằm bên trái).
/// Không có mức (loa không chỉnh được) thì bên phải chỉ là chữ.
struct NotchLevelHUD: View {
    let model: NotchSurface
    let hud: NotchHUD

    var body: some View {
        let e = model.collapsedExtents
        let h = model.notchHeight
        HStack(spacing: 0) {
            if model.wingsBothSides {
                icon.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16)
                    .frame(width: e.left, height: h)
                Color.clear.frame(width: model.notchWidth)
                meter.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 16)
                    .frame(width: e.right, height: h)
            } else {
                HStack(spacing: 9) { icon; meter }
                    .frame(width: e.left, height: h)
                Color.clear.frame(width: model.notchWidth)
            }
        }
        .frame(width: model.notchWidth + e.left + e.right, height: h)
    }

    private var icon: some View {
        Image(systemName: hud.symbol)
            .font(.system(size: model.notchHeight * 0.4, weight: .semibold))
            .foregroundStyle(hud.color)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: model.notchHeight * 0.66)
    }

    @ViewBuilder private var meter: some View {
        if let level = hud.level {
            HStack(spacing: 8) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(hud.color.opacity(0.2))
                        Capsule().fill(hud.color)
                            .frame(width: max(g.size.height, g.size.width * min(max(level, 0), 1)))
                            .opacity(level > 0 ? 1 : 0)
                    }
                }
                .frame(width: 44, height: 6)
                // Luôn chừa đủ chỗ cho "100%" theo đúng cỡ chữ (notch cao thì chữ to), số đổi không làm thanh nhảy.
                ZStack(alignment: .trailing) {
                    Text("100%").hidden()
                    Text(hud.text).foregroundStyle(hud.color)
                }
                .font(.system(size: model.notchHeight * 0.34, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
            }
            .animation(.easeOut(duration: 0.14), value: level)
        } else {
            Text(hud.text)
                .font(.system(size: model.notchHeight * 0.33, weight: .semibold))
                .foregroundStyle(hud.color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

/// Thẻ nhắc thả xuống dưới notch (pin yếu): hàng notch để trống, nội dung nằm bên dưới.
struct NotchAlertView: View {
    let model: NotchSurface
    let alert: NotchAlert

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.notchHeight)
            HStack(spacing: 12) {
                Image(systemName: alert.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(alert.tint)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(alert.tint.opacity(0.18)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(alert.title).foregroundStyle(.white)
                        Text(alert.value).foregroundStyle(alert.tint).monospacedDigit()
                    }
                    .font(.system(size: 13.5, weight: .bold))
                    Text(alert.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .frame(maxHeight: .infinity)
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Sóng nhạc theo màu ảnh bìa, chỉ chuyển động khi đang phát.
/// Không dùng symbolEffect của SF Symbol: nó bắt zMac vẽ lại mỗi khung hình (đo được ~9% CPU suốt lúc nghe nhạc).
/// Bốn thanh co giãn bằng CABasicAnimation, WindowServer tự chạy, zMac không làm gì (0% CPU).
struct NotchWaveform: View {
    let track: NowPlayingTrack
    let height: CGFloat

    var body: some View {
        PlayingBars(color: NSColor(ArtworkColor.of(track.artwork)), playing: track.isPlaying)
            .frame(width: height * 0.42, height: height * 0.42)
    }
}

struct PlayingBars: NSViewRepresentable {
    let color: NSColor
    let playing: Bool

    func makeNSView(context: Context) -> PlayingBarsView { PlayingBarsView() }
    func updateNSView(_ view: PlayingBarsView, context: Context) { view.configure(color: color, playing: playing) }
}

final class PlayingBarsView: NSView {
    private let bars: [CALayer] = (0..<4).map { _ in CALayer() }
    private var playing: Bool?
    /// Chiều cao khi dừng, và nhịp co giãn (giây) của từng thanh.
    private static let rest: [CGFloat] = [0.45, 0.8, 0.6, 0.35]
    private static let periods: [Double] = [0.47, 0.61, 0.39, 0.54]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in bars {
            bar.actions = ["transform": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let n = CGFloat(bars.count)
        let w = max(1.5, (bounds.width / (n * 1.7)).rounded(.down))
        let gap = (bounds.width - n * w) / (n - 1)
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(i) * (w + gap) + w / 2, y: bounds.midY)
            bar.cornerRadius = w / 2
        }
    }

    func configure(color: NSColor, playing: Bool) {
        for bar in bars { bar.backgroundColor = color.cgColor }
        guard playing != self.playing else { return }
        self.playing = playing
        for (i, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            bar.transform = CATransform3DMakeScale(1, Self.rest[i], 1)
            guard playing else { continue }
            let a = CABasicAnimation(keyPath: "transform.scale.y")
            a.fromValue = 0.25
            a.toValue = 1.0
            a.duration = Self.periods[i]
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.timeOffset = Double(i) * 0.13
            a.isRemovedOnCompletion = false
            bar.add(a, forKey: "bounce")
        }
    }
}

/// "Cánh" lúc thu gọn: hai bên notch, hoặc (chỉ bên trái) cả hai thứ nằm bên trái camera.
struct NotchWings<Left: View, Right: View>: View {
    let model: NotchSurface
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        let e = model.collapsedExtents
        let h = model.notchHeight
        HStack(spacing: 0) {
            if model.wingsBothSides {
                left.frame(width: e.left, height: h)
                Color.clear.frame(width: model.notchWidth)
                right.frame(width: e.right, height: h)
            } else {
                HStack(spacing: 8) { left; right }
                    .frame(width: e.left, height: h)
                Color.clear.frame(width: model.notchWidth)
            }
        }
        .frame(width: model.notchWidth + e.left + e.right, height: h)
    }
}

// MARK: - Lúc mở

struct NotchExpandedView: View {
    let model: NotchSurface

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                header
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 22)
                Color.clear.frame(width: model.notchWidth)
                status
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 22)
            }
            .frame(height: model.notchHeight)

            Group {
                if let claude, let request = claude.pending.first {
                    ClaudeRequestCard(module: claude, request: request, count: claude.pending.count)
                        .id(request.id)
                        .transition(.opacity)
                } else if model.showsTeam, let team = model.team {
                    NotchTeamView(team: team, notch: model)
                } else if model.tab == .controls {
                    NotchControlsView(model: model, controls: model.controls)
                } else if model.tab == .calendar, let cal = model.calendar {
                    NotchCalendarTab(model: model, cal: cal)
                } else {
                    tabContent
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
            // Thẻ Claude cao thấp theo nội dung: bám lên trên, không treo lửng giữa notch.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: claude == nil && !model.showsTeam ? .center : .top)
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var tabContent: some View {
        switch model.tab {
        case .nowPlaying, .team: NotchNowPlayingView(model: model)
        case .controls: NotchControlsView(model: model, controls: model.controls)
        case .calendar:
            if let cal = model.calendar { NotchCalendarTab(model: model, cal: cal) } else { NotchNowPlayingView(model: model) }
        case .timer: NotchTimerView(timer: model.timer)
        case .activity: NotchActivityView(model: model, monitor: model.activity)
        case .shelf: NotchShelfView(model: model)
        case .pet:
            if let pet = ModuleManager.shared.module(PetModule.self) {
                PetTabView(pet: pet, musicPlaying: model.track?.isPlaying == true, compact: false)
            } else {
                NotchNowPlayingView(model: model)
            }
        }
    }

    /// Có yêu cầu Claude đang chờ thì thẻ duyệt thay cho tab nhạc / kệ.
    private var claude: ClaudeModule? {
        guard let c = ModuleManager.shared.module(ClaudeModule.self), !c.pending.isEmpty else { return nil }
        return c
    }

    /// Bên trái camera: tab (hoặc nhãn Claude Code), rồi chấm micro / camera. Bên phải đã nhiều thứ, để hai bên cân.
    private var header: some View {
        HStack(spacing: 12) {
            if claude != nil {
                Label("Claude Code", systemImage: "sparkle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ZTheme.orange.light)
                    .padding(.horizontal, 8)
            } else {
                tabs
            }
            if model.showsPrivacyChip {
                PrivacyChip(micApps: model.micApps, camera: model.cameraOn)
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            tabButton(.nowPlaying, symbol: "music.note", title: L("Nhạc", "Music"))
            tabButton(.controls, symbol: "switch.2", title: L("Điều khiển", "Controls"))
            if model.calendar != nil {
                tabButton(.calendar, symbol: "calendar", title: L("Lịch", "Calendar"))
            }
            tabButton(.shelf, symbol: "tray", title: L("Kệ", "Shelf") + (model.shelf.isEmpty ? "" : " \(model.shelf.count)"))
            tabButton(.timer, symbol: "timer", title: L("Hẹn giờ", "Timer"))
            tabButton(.activity, symbol: "waveform.path.ecg", title: L("Hệ thống", "Activity"))
            if hasPetTab {
                tabButton(.pet, symbol: "pawprint.fill", title: ModuleManager.shared.module(PetModule.self)?.displayName ?? L("Thú cưng", "Pet"))
            }
            if let team = model.team {
                tabButton(.team, symbol: "person.2.fill", title: "TeamLink", badge: team.totalUnread)
            }
        }
    }

    private var hasPetTab: Bool { ModuleManager.shared.module(PetModule.self) != nil }

    /// Tab chỉ có icon (tên hiện khi rê chuột), tab đang chọn có nền sáng: hàng trên ngắn lại, notch bớt rộng (bề
    /// rộng mỗi bên camera theo bên dài hơn, xem `NotchSurface.headerSide`).
    private func tabButton(_ tab: NotchModule.Tab, symbol: String, title: String, badge: Int = 0) -> some View {
        let selected = model.tab == tab
        return Button { withAnimation(.easeInOut(duration: 0.2)) { model.tab = tab } } label: {
            Label(title, systemImage: symbol)
                .labelStyle(TabLabelStyle(iconOnly: true))
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(Capsule().fill(.white.opacity(selected ? 0.16 : 0)))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.55))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 && !selected { TeamBadge(count: badge).offset(x: 4, y: -3) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 10) {
            if model.showsClaudeUsage, let claude = ModuleManager.shared.module(ClaudeModule.self), let usage = claude.usage {
                ClaudeUsageBadge(usage: usage, stale: claude.usageStale)
            }
            if let dev = ModuleManager.shared.module(DevicesModule.self), dev.showInNotch, !dev.devices.isEmpty {
                DeviceBatteryChips(devices: dev.devices, lowLevel: dev.lowLevel)
            }
            if let keepAwake = ModuleManager.shared.module(KeepAwakeModule.self) {
                Button {
                    keepAwake.isActive ? keepAwake.deactivate() : keepAwake.activate(minutes: nil)
                } label: {
                    Image(systemName: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(keepAwake.isActive ? Color.orange : Color.white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .help(keepAwake.isActive ? L("Đang giữ máy thức, bấm để tắt", "Keeping awake, click to stop")
                                         : L("Giữ máy thức", "Keep awake"))
            }
            if let b = model.battery {
                // Có hạn mức Claude thì chỉ còn icon pin (thanh menu đã có số %), để hàng trên không chật.
                HStack(spacing: 4) {
                    Image(systemName: Self.batterySymbol(b))
                    if !model.showsClaudeUsage { Text("\(b.percent)%").monospacedDigit() }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(b.externalConnected ? Color.green : (b.percent <= 10 ? Color(hex: 0xFF5F57) : Color.white.opacity(0.85)))
                .help("\(b.percent)%")
            }
        }
    }

    static func batterySymbol(_ b: BatterySnapshot) -> String {
        if b.isCharging { return "battery.100percent.bolt" }
        switch b.percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

struct TabLabelStyle: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if !iconOnly { configuration.title }
        }
    }
}

struct NotchNowPlayingView: View {
    let model: NotchSurface

    var body: some View {
        VStack(spacing: 10) {
            player
            // Lời dưới trình phát: có lời thì hai dòng chạy theo nhạc, không có thì báo (`showsInlineLyrics`).
            if model.showsInlineLyrics {
                NotchInlineLyrics(model: model)
                    .frame(height: 36)
                    .transition(.opacity)
            }
        }
        .background(alignment: .leading) { glow }
    }

    /// Hàng trên: ảnh bìa, tên bài / ca sĩ, nút điều khiển kèm âm lượng và nút Lời. Dưới: thanh thời gian cả chiều ngang.
    @ViewBuilder private var player: some View {
        let track = model.track
        let tint = ArtworkColor.of(track?.artwork)
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                Button { model.openPlayer() } label: { NotchCover(track: track, tint: tint, size: 72) }
                    .buttonStyle(.plain)
                    .help(L("Mở trình phát", "Open player"))
                info(track, tint).frame(maxWidth: .infinity, alignment: .leading)
                // Hai hàng cùng bề rộng như mẫu: ⏪ thẳng trên mép trái hàng dưới, ⏸ ở giữa, ⏩ thẳng trên cuối thanh âm
                // lượng (cũng là mép phải của thanh thời gian).
                VStack(spacing: 8) {
                    HStack(spacing: 0) {
                        PlayerButton(symbol: "backward.fill", size: 17) { model.previousTrack() }
                        Spacer(minLength: 0)
                        PlayerButton(symbol: track?.isPlaying == true ? "pause.fill" : "play.fill", size: 25) { model.playPause() }
                        Spacer(minLength: 0)
                        PlayerButton(symbol: "forward.fill", size: 17) { model.nextTrack() }
                    }
                    .opacity(track == nil ? 0.4 : 1)
                    PlayerVolume(tint: tint)
                }
                .frame(width: 184)
            }
            if let t = track {
                NotchScrubber(track: t, tint: tint, onSeek: model.canSeek ? { model.seek(to: $0) } : nil)
            }
        }
    }

    @ViewBuilder private func info(_ track: NowPlayingTrack?, _ tint: Color) -> some View {
        if let t = track {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(t.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                    // Sóng nhạc Core Animation: chạy khi đang phát, 0% CPU.
                    PlayingBars(color: NSColor(tint), playing: t.isPlaying)
                        .frame(width: 13, height: 12)
                        .opacity(t.isPlaying ? 1 : 0.5)
                }
                Text(Self.subtitle(t))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Chưa có nhạc đang phát", "Nothing playing")).font(.system(size: 16, weight: .bold))
                Text(L("Phát nhạc ở bất kỳ app nào, kể cả trình duyệt, bài sẽ hiện ở đây.",
                       "Play something in any app, browsers included, and it shows up here."))
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Nền là chính ảnh bìa, làm mờ và mờ dần ra mép: màu của bài trải ra cả khung (cả phần lời). Ảnh tĩnh, chỉ vẽ
    /// khi notch mở.
    @ViewBuilder private var glow: some View {
        if let art = model.track?.artwork {
            let h: CGFloat = model.showsInlineLyrics ? 290 : 220
            Image(nsImage: art)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 360, height: h)
                .blur(radius: 46)
                .saturation(1.3)
                .opacity(0.55)
                .mask(RadialGradient(colors: [.black, .black.opacity(0.4), .clear], center: .center, startRadius: 30, endRadius: 190))
                .offset(x: -70)
                .allowsHitTesting(false)
        }
    }

    /// "Ca sĩ · Spotify": thêm tên app đang phát cho dễ biết nhạc từ đâu.
    static func subtitle(_ t: NowPlayingTrack) -> String {
        let who = t.artist.isEmpty ? t.album : t.artist
        guard let app = NotchIcons.name(for: t.bundleID) else { return who }
        return who.isEmpty ? app : "\(who) · \(app)"
    }
}

/// Ảnh bìa lớn, bo góc, quầng sáng theo màu bài, icon app nguồn ở góc dưới.
struct NotchCover: View {
    let track: NowPlayingTrack?
    let tint: Color
    var size: CGFloat = 96

    var body: some View {
        let corner = size * 0.19
        let badge = (size * 0.3).rounded()
        NotchArtwork(track: track, size: size, corner: corner)
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
            .shadow(color: tint.opacity(track?.artwork == nil ? 0 : 0.6), radius: size * 0.2, y: 4)
            .overlay(alignment: .bottomTrailing) {
                if track?.artwork != nil, let icon = NotchIcons.icon(for: track?.bundleID) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: badge, height: badge)
                        .background(Circle().fill(.black).padding(-2))
                        .offset(x: badge * 0.27, y: badge * 0.27)
                }
            }
    }
}

/// Thanh thời gian của trình phát: phần đã phát là sóng lượn (chạy khi đang phát, phẳng khi dừng), phần còn lại là
/// đường mảnh, nút kéo là vạch dọc; thời gian đã phát / còn lại nằm dưới. Kéo hoặc bấm để tua.
struct NotchScrubber: View {
    let track: NowPlayingTrack
    let tint: Color
    let onSeek: ((Double) -> Void)?
    @State private var hover = false
    /// 0...1 trong lúc kéo.
    @State private var drag: Double?

    var body: some View {
        if let d = track.duration, d > 0, track.position != nil {
            if track.isPlaying && drag == nil {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in bar(track.elapsed(at: ctx.date) ?? 0, d) }
            } else {
                bar(drag.map { $0 * d } ?? (track.elapsed(at: Date()) ?? 0), d)
            }
        } else {
            // Không biết thời lượng (livestream, trình duyệt không báo): sóng chạy cả thanh, không tua được. Vẫn chừa chỗ
            // hàng thời gian để khối trình phát cao như mọi bài, không bị đẩy lệch lên.
            VStack(spacing: 3) {
                WavyProgress(progress: 1, playing: track.isPlaying, tint: NSColor(tint), jump: true, active: false, showsKnob: false)
                    .frame(height: 16)
                Text(" ").font(.system(size: 10, weight: .medium).monospacedDigit())
            }
        }
    }

    private func bar(_ elapsed: Double, _ duration: Double) -> some View {
        let frac = min(max(drag ?? elapsed / duration, 0), 1)
        let active = onSeek != nil && (hover || drag != nil)
        return VStack(spacing: 3) {
            GeometryReader { g in
                WavyProgress(progress: frac, playing: track.isPlaying && drag == nil, tint: NSColor(tint),
                             jump: drag != nil, active: active)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard onSeek != nil, g.size.width > 0 else { return }
                            drag = min(max(v.location.x / g.size.width, 0), 1)
                        }
                        .onEnded { v in
                            guard let onSeek, g.size.width > 0 else { return }
                            onSeek(min(max(v.location.x / g.size.width, 0), 1) * duration)
                            drag = nil
                        })
            }
            .frame(height: 16)
            .onHover { hover = $0 }
            HStack {
                Text(NotchProgress.format(elapsed))
                Spacer(minLength: 0)
                Text("-" + NotchProgress.format(max(duration - elapsed, 0)))
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
        }
        .help(onSeek == nil ? "" : L("Kéo để tua", "Drag to seek"))
    }
}

struct WavyProgress: NSViewRepresentable {
    let progress: Double
    let playing: Bool
    let tint: NSColor
    /// Đang kéo: nút kéo đi theo chuột ngay, không trượt.
    let jump: Bool
    /// Rê chuột / đang kéo: nút kéo cao hơn.
    let active: Bool
    /// Không biết thời lượng: sóng chạy cả thanh, không có nút kéo.
    var showsKnob = true

    func makeNSView(context: Context) -> WavyProgressView { WavyProgressView() }

    func updateNSView(_ v: WavyProgressView, context: Context) {
        v.configure(progress: progress, playing: playing, tint: tint, jump: jump, active: active, showsKnob: showsKnob)
    }
}

/// Nút của trình phát: khung vừa khít icon (mép icon thẳng hàng với thanh bên dưới), vùng bấm và vòng sáng khi rê
/// chuột rộng thêm 8pt mỗi bên mà không chiếm chỗ.
struct PlayerButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(height: size + 6)
                .padding(8)
                .background(Circle().fill(.white.opacity(hover ? 0.12 : 0)))
                .contentShape(Circle())
                .padding(-8)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Âm lượng loa đang dùng, cạnh nút điều khiển của trình phát. Module Âm thanh luôn nghe thay đổi nên phím âm lượng
/// cũng cập nhật thanh này. Loa không chỉnh được (TV qua HDMI) thì mờ đi; tắt module Âm thanh thì không hiện.
struct PlayerVolume: View {
    let tint: Color

    var body: some View {
        if let audio = ModuleManager.shared.module(AudioModule.self) {
            let settable = ZAudioHAL.canSetVolume(audio.outputID, output: true) || audio.previewSettable
            let v = audio.outputMuted ? 0 : Double(audio.outputVolume)
            HStack(spacing: 6) {
                Button { audio.toggleOutputMute() } label: {
                    Image(systemName: MediaKeyEvent.volumeSymbol(v, muted: audio.outputMuted))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(audio.outputMuted ? L("Bật tiếng", "Unmute") : L("Tắt tiếng", "Mute"))
                ControlSlider(value: v, tint: tint) { audio.setOutputVolume(Float($0)) }
                    .frame(maxWidth: .infinity)
                    .disabled(!settable)
                    .opacity(settable ? 1 : 0.35)
            }
            .help(settable ? "\(Int((v * 100).rounded()))%" : L("Loa này chỉnh âm lượng trên chính nó", "This output has its own volume control"))
        }
    }
}

/// Vẽ bằng Core Animation: sóng là CAShapeLayer dài hơn khung một bước sóng, dịch ngang lặp mãi (render server làm,
/// app không vẽ lại mỗi khung hình), bị cắt tới chỗ đang phát. Tiến độ đổi mỗi giây thì trượt mượt trong 1 giây.
final class WavyProgressView: NSView {
    private let clip = CALayer()
    private let wave = CAShapeLayer()
    private let rest = CALayer()
    private let knob = CALayer()
    private var progress: Double = 0
    private var playing = false
    private var active = false
    private var waveWidth: CGFloat = 0
    private var configured = false
    private var showsKnob = true
    private static let wavelength: CGFloat = 14
    private static let amplitude: CGFloat = 2.5

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clip.masksToBounds = true
        wave.fillColor = nil
        wave.lineWidth = 2.4
        wave.lineCap = .round
        wave.lineJoin = .round
        rest.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        knob.backgroundColor = NSColor.white.cgColor
        knob.shadowColor = NSColor.black.cgColor
        knob.shadowOpacity = 0.35
        knob.shadowRadius = 1.5
        knob.shadowOffset = .zero
        clip.addSublayer(wave)
        for l in [rest, clip, knob] { layer?.addSublayer(l) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for l in [clip, wave, rest, knob] { l.contentsScale = scale }
    }

    override func layout() {
        super.layout()
        let w = bounds.width + 2 * Self.wavelength
        if abs(w - waveWidth) > 0.5 {
            waveWidth = w
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            wave.frame = CGRect(x: -Self.wavelength, y: 0, width: w, height: bounds.height)
            wave.path = path(playing ? Self.amplitude : 0)
            CATransaction.commit()
        }
        place(animated: false)
    }

    func configure(progress p: Double, playing: Bool, tint: NSColor, jump: Bool, active: Bool, showsKnob: Bool = true) {
        wave.strokeColor = tint.cgColor
        if showsKnob != self.showsKnob {
            self.showsKnob = showsKnob
            knob.isHidden = !showsKnob
            rest.isHidden = !showsKnob
        }
        let p = min(max(p, 0), 1)
        // Mỗi giây tiến một chút: trượt; tua, đổi bài, đang kéo: nhảy.
        let smooth = configured && playing && !jump && p >= progress && p - progress < 0.05
        progress = p
        let activeChanged = active != self.active
        self.active = active
        place(animated: smooth, knobOnly: !smooth && activeChanged)
        if !configured || playing != self.playing {
            self.playing = playing
            flow()
        }
        configured = true
    }

    /// Sóng chạy khi đang phát; dừng thì duỗi phẳng (path đổi có animation ngầm của CAShapeLayer).
    private func flow() {
        wave.removeAnimation(forKey: "flow")
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.35)
        wave.path = path(playing ? Self.amplitude : 0)
        CATransaction.commit()
        guard playing else { return }
        let a = CABasicAnimation(keyPath: "transform.translation.x")
        a.fromValue = 0
        a.toValue = Self.wavelength
        a.duration = 1.1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        wave.add(a, forKey: "flow")
    }

    private func path(_ amplitude: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let mid = bounds.height / 2
        p.move(to: CGPoint(x: 0, y: mid))
        var x: CGFloat = 0
        while x < waveWidth {
            x = min(waveWidth, x + 1)
            p.addLine(to: CGPoint(x: x, y: mid + amplitude * sin(x / Self.wavelength * 2 * .pi)))
        }
        return p
    }

    private func place(animated: Bool, knobOnly: Bool = false) {
        let w = bounds.width, h = bounds.height, mid = h / 2
        guard w > 0 else { return }
        let x = showsKnob ? w * progress : w
        let gap: CGFloat = showsKnob ? 4 : 0
        let kh: CGFloat = active ? 16 : 12
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(1)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        } else if knobOnly {
            CATransaction.setAnimationDuration(0.12)
        } else {
            CATransaction.setDisableActions(true)
        }
        clip.frame = CGRect(x: 0, y: 0, width: max(0, x - gap), height: h)
        rest.frame = CGRect(x: min(w, x + gap), y: mid - 1, width: max(0, w - x - gap), height: 2)
        rest.cornerRadius = 1
        knob.frame = CGRect(x: x - 2, y: mid - kh / 2, width: 4, height: kh)
        knob.cornerRadius = 2
        CATransaction.commit()
    }
}

/// Màu chủ đạo của ảnh bìa (vẽ xuống 1×1 pixel), làm sáng lên để nổi trên nền đen. Chỉ tính lại khi đổi ảnh.
enum ArtworkColor {
    @MainActor private static var last: (image: NSImage, color: Color)?

    @MainActor static func of(_ image: NSImage?) -> Color {
        guard let image else { return ZTheme.green.light }
        if let last, last.image === image { return last.color }
        var color = ZTheme.green.light
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 4, bitsPerPixel: 32),
           let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            image.draw(in: NSRect(x: 0, y: 0, width: 1, height: 1))
            NSGraphicsContext.restoreGraphicsState()
            if let c = rep.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) {
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                color = Color(hue: Double(h), saturation: Double(min(max(s, 0.45), 0.85)), brightness: Double(max(b, 0.85)))
            }
        }
        last = (image, color)
        return color
    }
}

struct NotchArtwork: View {
    let track: NowPlayingTrack?
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        Group {
            if let art = track?.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
            } else if let icon = NotchIcons.icon(for: track?.bundleID) {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).padding(size * 0.1)
                    .background(Color.white.opacity(0.07))
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.08))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Icon app theo bundle id, nhớ tạm trong lúc module chạy.
enum NotchIcons {
    @MainActor static var cache: [String: NSImage] = [:]

    @MainActor static func icon(for bundleID: String?) -> NSImage? {
        guard let id = bundleID, !id.isEmpty else { return nil }
        if let c = cache[id] { return c }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache[id] = img
        return img
    }

    @MainActor static var names: [String: String] = [:]

    /// Tên hiển thị của app ("Spotify", "Brave Browser").
    @MainActor static func name(for bundleID: String?) -> String? {
        guard let id = bundleID, !id.isEmpty else { return nil }
        if let n = names[id] { return n }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let n = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        names[id] = n
        return n
    }
}

struct NotchControl: View {
    let symbol: String
    var size: CGFloat = 16
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 18, height: size + 14)
                .background(Circle().fill(.white.opacity(hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Thanh tiến độ. TimelineView chỉ chạy khi notch đang mở và đang phát (bị huỷ cùng cây view khi thu gọn).
struct NotchProgress: View {
    let track: NowPlayingTrack
    var tint: Color = .white

    var body: some View {
        if let d = track.duration, d > 0, track.position != nil {
            if track.isPlaying {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in bar(track.elapsed(at: ctx.date) ?? 0, d) }
            } else {
                bar(track.elapsed(at: Date()) ?? 0, d)
            }
        } else if let d = track.duration, d > 0 {
            Text(Self.format(d)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
        }
    }

    private func bar(_ elapsed: Double, _ duration: Double) -> some View {
        HStack(spacing: 8) {
            Text(Self.format(elapsed))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule().fill(LinearGradient(colors: [tint.opacity(0.9), .white], startPoint: .leading, endPoint: .trailing))
                        .frame(width: g.size.width * min(max(elapsed / duration, 0), 1))
                }
            }
            .frame(height: 4)
            Text(Self.format(duration))
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(.white.opacity(0.55))
    }

    static func format(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - Kệ file

struct NotchShelfView: View {
    let model: NotchSurface

    var body: some View {
        if model.shelf.isEmpty {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(.white.opacity(model.dropTargeted ? 0.8 : 0.3))
                .overlay {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 22))
                        Text(L("Kéo file vào đây để để tạm", "Drop files here to park them"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.6))
                }
        } else {
            VStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.shelf, id: \.self) { url in NotchShelfTile(url: url, model: model) }
                    }
                    .padding(.vertical, 2)
                }
                .overlay {
                    if model.dropTargeted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(0.7), lineWidth: 1.5)
                    }
                }
                HStack(spacing: 14) {
                    Text("\(model.shelf.count) file").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Button { model.airDropShelf() } label: {
                        Label("AirDrop", systemImage: "airplayaudio").font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    Button { model.clearShelf() } label: {
                        Label(L("Xoá hết", "Clear"), systemImage: "trash").font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.white.opacity(0.75))
            }
        }
    }
}

struct NotchShelfTile: View {
    let url: URL
    let model: NotchSurface
    @State private var hover = false

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 42, height: 42)
            Text(url.lastPathComponent)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 72)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(hover ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { model.removeFromShelf(url) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help(L("Bỏ khỏi kệ", "Remove from shelf"))
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button(L("Mở", "Open")) { NSWorkspace.shared.open(url) }
            Button(L("Hiện trong Finder", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button(L("Bỏ khỏi kệ", "Remove from shelf")) { model.removeFromShelf(url) }
        }
        .help(url.path)
    }
}

/// Hàng trên lúc mở: camera đang bật (xanh), app đang dùng micro (cam, kèm icon app).
struct PrivacyChip: View {
    let micApps: Set<String>
    let camera: Bool

    var body: some View {
        let apps = micApps.sorted()
        HStack(spacing: 4) {
            if camera {
                Image(systemName: "video.fill").foregroundStyle(ZTheme.green.light)
            }
            if !apps.isEmpty {
                Image(systemName: "mic.fill").foregroundStyle(ZTheme.orange.light)
                ForEach(apps.prefix(2), id: \.self) { id in
                    if let icon = NotchIcons.icon(for: id) {
                        Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                    }
                }
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .help(help(apps))
    }

    private func help(_ apps: [String]) -> String {
        var parts: [String] = []
        if camera { parts.append(L("Camera đang bật", "Camera is on")) }
        if !apps.isEmpty {
            let names = apps.map { NotchIcons.name(for: $0) ?? $0 }.joined(separator: ", ")
            parts.append(L("Đang dùng micro: \(names)", "Using the mic: \(names)"))
        }
        return parts.joined(separator: " · ")
    }
}
