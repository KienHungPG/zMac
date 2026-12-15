import AppKit
import SwiftUI

// Hẹn giờ trên notch. Một mốc kết thúc, hẹn đúng một lần bằng asyncAfter(wallDeadline:) (tính cả lúc máy ngủ),
// không timer lặp. Vòng đếm ngược là CABasicAnimation (WindowServer tự chạy, zMac 0% CPU); chữ lúc thu gọn chỉ đổi
// mỗi phút (TimelineView(.explicit)); đồng hồ giây chỉ có lúc notch mở.

// MARK: - Hàm thuần (có test)

enum TimerMath {
    /// Chữ ngắn lúc thu gọn: số phút còn lại làm tròn lên ("25m", phút cuối "1m").
    static func shortLabel(_ remaining: TimeInterval) -> String {
        "\(max(Int((remaining / 60).rounded(.up)), 0))m"
    }

    /// Bao nhiêu giây nữa thì `shortLabel` đổi: ngay sau mỗi mốc phút tròn tính ngược từ lúc kết thúc.
    static func labelChangeDelays(remaining: TimeInterval) -> [TimeInterval] {
        guard remaining > 0 else { return [] }
        let whole = Int((remaining / 60).rounded(.down))
        guard whole >= 1 else { return [] }
        return (1...whole).reversed().map { remaining - Double($0) * 60 + 0.05 }
    }

    /// Các lúc `shortLabel` đổi, để TimelineView(.explicit) chỉ vẽ lại đúng lúc đó.
    static func labelChanges(now: Date, end: Date) -> [Date] {
        // Mốc đầu là bây giờ: TimelineView vẽ lần đầu theo mốc đầu tiên trong danh sách.
        [now] + labelChangeDelays(remaining: end.timeIntervalSince(now)).map { now.addingTimeInterval($0) }
    }

    /// Phần vòng còn lại, 0...1.
    static func fraction(remaining: TimeInterval, total: TimeInterval) -> Double {
        total > 0 ? min(max(remaining / total, 0), 1) : 0
    }

    /// Đồng hồ: "4:05", "24:05", từ một giờ trở lên "1:02:05".
    static func clock(_ remaining: TimeInterval) -> String {
        let s = max(Int(remaining.rounded(.up)), 0)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Bước của nút − / + khi chọn số phút: dưới 10 phút đi 1 phút, từ 10 trở lên đi 5 phút (lẻ thì về mốc 5 gần
    /// nhất trước). Trong khoảng 1…180.
    static func step(_ minutes: Int, up: Bool) -> Int {
        let next: Int
        if up {
            next = minutes < 10 ? minutes + 1 : (minutes / 5 + 1) * 5
        } else if minutes <= 10 {
            next = minutes - 1
        } else {
            next = minutes % 5 == 0 ? minutes - 5 : minutes / 5 * 5
        }
        return min(max(next, 1), 180)
    }

    /// Vòng lúc chưa hẹn: số phút đang chọn trên mặt 60 phút (như đồng hồ hẹn giờ bếp), quá 60 thì đầy vòng.
    static func dialFraction(minutes: Int) -> Double {
        min(max(Double(minutes) / 60, 0), 1)
    }

    /// "25 phút", "1 giờ 30 phút".
    @MainActor static func duration(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 60 { return L("\(m) phút", "\(m) min") }
        let h = m / 60, r = m % 60
        return r == 0 ? L("\(h) giờ", "\(h) h") : L("\(h) giờ \(r) phút", "\(h) h \(r) min")
    }
}

// MARK: - Pomodoro (hàm thuần, có test)

/// Một vòng Pomodoro: 4 phiên tập trung, xen nghỉ ngắn; sau phiên cuối là nghỉ dài, hết nghỉ dài thì xong vòng.
enum Pomodoro {
    enum Phase: Equatable {
        /// Phiên tập trung thứ n (1…4).
        case focus(Int)
        /// Nghỉ ngắn sau phiên n.
        case shortBreak(Int)
        case longBreak
    }

    static let sessionsPerSet = 4
    static let longBreakMinutes = 15

    /// Pha kế tiếp; nil = xong vòng (sau nghỉ dài).
    static func next(after p: Phase) -> Phase? {
        switch p {
        case .focus(let n): n >= sessionsPerSet ? .longBreak : .shortBreak(n)
        case .shortBreak(let n): .focus(n + 1)
        case .longBreak: nil
        }
    }

    static func minutes(_ p: Phase, focus: Int, shortBreak: Int) -> Int {
        switch p {
        case .focus: focus
        case .shortBreak: shortBreak
        case .longBreak: longBreakMinutes
        }
    }

    static func isFocus(_ p: Phase) -> Bool {
        if case .focus = p { return true }
        return false
    }

    /// Số phiên đã xong trong vòng hiện tại (để vẽ chấm).
    static func completed(in p: Phase) -> Int {
        switch p {
        case .focus(let n): n - 1
        case .shortBreak(let n): n
        case .longBreak: sessionsPerSet
        }
    }
}

// MARK: - Trạng thái

@MainActor @Observable
final class NotchTimer {
    enum Mode: String { case timer, pomodoro }

    /// Báo khi hết giờ: hẹn giờ thường, hoặc hết một pha Pomodoro (`next` nil = xong vòng).
    enum Finish {
        case timer(TimeInterval)
        case phase(done: Pomodoro.Phase, next: Pomodoro.Phase?)
    }

    enum State: Equatable {
        case idle
        case running(end: Date, total: TimeInterval)
        case paused(remaining: TimeInterval, total: TimeInterval)
    }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onChange?() } }
    }
    /// Bật / tắt / tạm dừng: notch đổi cỡ cánh.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Hết giờ / hết một pha Pomodoro: notch báo và phát chuông.
    @ObservationIgnored var onFinish: ((Finish) -> Void)?

    /// Tab Hẹn giờ đang ở chế độ nào (lúc chưa chạy).
    var mode = Mode(rawValue: Pref.string("notch.timerMode", "timer")) ?? .timer {
        didSet { Pref.set("notch.timerMode", mode.rawValue) }
    }
    var focusMinutes = Pref.int("notch.pomodoroFocus", 25) {
        didSet { Pref.set("notch.pomodoroFocus", focusMinutes) }
    }
    var breakMinutes = Pref.int("notch.pomodoroBreak", 5) {
        didSet { Pref.set("notch.pomodoroBreak", breakMinutes) }
    }
    /// Pha Pomodoro đang chạy; nil = hẹn giờ thường hoặc không chạy gì.
    private(set) var phase: Pomodoro.Phase?
    /// Số phiên tập trung đã xong hôm nay (qua ngày thì về 0).
    private(set) var todaySessions = 0
    @ObservationIgnored private var work: DispatchWorkItem?

    var isActive: Bool { state != .idle }

    static let presets: [Double] = [5, 10, 15, 25, 45, 60]

    /// Số phút chọn bằng − / + (nhớ lần trước).
    var customMinutes = Pref.int("notch.timerMinutes", 20) {
        didSet { Pref.set("notch.timerMinutes", customMinutes) }
    }

    init() {
        refreshToday()
    }

    func start(minutes: Double) {
        phase = nil
        run(remaining: minutes * 60, total: minutes * 60)
    }

    func startPomodoro() {
        refreshToday()
        begin(.focus(1))
    }

    /// Sang pha kế ngay; bỏ qua phiên tập trung thì không tính.
    func skipPhase() {
        guard let p = phase else { return }
        advance(from: p, completed: false)
    }

    private func begin(_ p: Pomodoro.Phase) {
        phase = p
        let s = Double(Pomodoro.minutes(p, focus: focusMinutes, shortBreak: breakMinutes)) * 60
        run(remaining: s, total: s)
    }

    private func advance(from p: Pomodoro.Phase, completed: Bool) {
        if completed && Pomodoro.isFocus(p) { countSession() }
        let next = Pomodoro.next(after: p)
        if let next {
            begin(next)
        } else {
            work?.cancel()
            work = nil
            phase = nil
            state = .idle
        }
        if completed { onFinish?(.phase(done: p, next: next)) }
    }

    /// Đọc lại số phiên hôm nay (lưu theo ngày "yyyy-M-d").
    func refreshToday() {
        let n = Pref.string("notch.pomodoroDay", "") == Self.todayKey ? Pref.int("notch.pomodoroCount", 0) : 0
        if n != todaySessions { todaySessions = n }
    }

    private func countSession() {
        let key = Self.todayKey
        if Pref.string("notch.pomodoroDay", "") != key {
            Pref.set("notch.pomodoroDay", key)
            todaySessions = 0
        }
        todaySessions += 1
        Pref.set("notch.pomodoroCount", todaySessions)
    }

    private static var todayKey: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// Màu của vòng / cánh: tập trung cam, nghỉ xanh.
    var tint: Color {
        guard let phase, !Pomodoro.isFocus(phase) else { return ZTheme.orange.light }
        return ZTheme.green.light
    }

    func pause() {
        guard case .running(let end, let total) = state else { return }
        work?.cancel()
        work = nil
        state = .paused(remaining: max(end.timeIntervalSinceNow, 0), total: total)
    }

    func resume() {
        guard case .paused(let remaining, let total) = state else { return }
        run(remaining: remaining, total: total)
    }

    /// Thêm phút; đang không hẹn thì bắt đầu luôn.
    func add(minutes: Double) {
        let extra = minutes * 60
        switch state {
        case .idle: start(minutes: minutes)
        case .running(let end, let total): run(remaining: end.timeIntervalSinceNow + extra, total: total + extra)
        case .paused(let remaining, let total): state = .paused(remaining: remaining + extra, total: total + extra)
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        phase = nil
        state = .idle
    }

    private func run(remaining: TimeInterval, total: TimeInterval) {
        work?.cancel()
        state = .running(end: Date().addingTimeInterval(remaining), total: total)
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        work = w
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(remaining, 0), execute: w)
    }

    private func finish() {
        guard case .running(_, let total) = state else { return }
        work = nil
        if let p = phase {
            advance(from: p, completed: true)
            return
        }
        state = .idle
        onFinish?(.timer(total))
    }
}

// MARK: - Giao diện

/// Cánh notch lúc thu gọn: vòng đếm ngược và số phút còn lại.
struct TimerWing: View {
    let timer: NotchTimer
    let height: CGFloat

    var body: some View {
        HStack(spacing: 5) {
            TimerRing(state: timer.state, lineWidth: max(2, height * 0.08), color: timer.tint)
                .frame(width: height * 0.5, height: height * 0.5)
            TimerShortLabel(state: timer.state)
                .font(.system(size: height * 0.36, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(timer.tint)
    }
}

/// Số phút còn lại, chỉ vẽ lại lúc sang phút mới.
struct TimerShortLabel: View {
    let state: NotchTimer.State

    var body: some View {
        switch state {
        case .running(let end, _):
            TimelineView(.explicit(TimerMath.labelChanges(now: Date(), end: end))) { ctx in
                Text(TimerMath.shortLabel(end.timeIntervalSince(ctx.date)))
            }
        case .paused(let remaining, _):
            Text(TimerMath.shortLabel(remaining)).opacity(0.55)
        case .idle:
            EmptyView()
        }
    }
}

/// Vòng đếm ngược: CAShapeLayer, strokeEnd chạy từ phần còn lại về 0 trong đúng thời gian còn lại.
struct TimerRing: NSViewRepresentable {
    let state: NotchTimer.State
    var lineWidth: CGFloat = 2.5
    /// Lúc chưa hẹn: phần vòng sáng (số phút đang chọn).
    var idleFraction: Double = 0
    /// Cam: hẹn giờ, Pomodoro tập trung; xanh: Pomodoro nghỉ.
    var color: Color = ZTheme.orange.light

    func makeNSView(context: Context) -> TimerRingView { TimerRingView() }

    func updateNSView(_ view: TimerRingView, context: Context) {
        view.configure(state: state, lineWidth: lineWidth, color: NSColor(color), idleFraction: idleFraction)
    }
}

final class TimerRingView: NSView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private var shown: NotchTimer.State?
    private var shownIdle: Double = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [track, arc] {
            l.fillColor = nil
            l.lineCap = .round
            l.actions = ["strokeEnd": NSNull(), "path": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull()]
            layer?.addSublayer(l)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let r = (min(bounds.width, bounds.height) - arc.lineWidth) / 2
        guard r > 0 else { return }
        // Bắt đầu ở 12 giờ, đi theo chiều kim đồng hồ: strokeEnd giảm thì vòng rút về 12 giờ.
        let p = CGMutablePath()
        p.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: r, startAngle: .pi / 2,
                 endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for l in [track, arc] {
            l.frame = bounds
            l.path = p
        }
    }

    func configure(state: NotchTimer.State, lineWidth: CGFloat, color: NSColor, idleFraction: Double = 0) {
        track.strokeColor = color.withAlphaComponent(0.25).cgColor
        arc.strokeColor = color.cgColor
        if track.lineWidth != lineWidth {
            track.lineWidth = lineWidth
            arc.lineWidth = lineWidth
            needsLayout = true
        }
        guard state != shown || (state == .idle && idleFraction != shownIdle) else { return }
        shown = state
        shownIdle = idleFraction
        arc.removeAllAnimations()
        switch state {
        case .running(let end, let total):
            let remaining = max(end.timeIntervalSinceNow, 0)
            let start = TimerMath.fraction(remaining: remaining, total: total)
            // Giá trị gốc là phần còn lại lúc này: hoạt hình có bị gỡ thì vòng vẫn đúng tới lúc dựng lại.
            arc.strokeEnd = start
            let a = CABasicAnimation(keyPath: "strokeEnd")
            a.fromValue = start
            a.toValue = 0
            a.duration = remaining
            a.isRemovedOnCompletion = false
            a.fillMode = .forwards
            arc.add(a, forKey: "countdown")
        case .paused(let remaining, let total):
            arc.strokeEnd = TimerMath.fraction(remaining: remaining, total: total)
        case .idle:
            arc.strokeEnd = idleFraction
        }
    }
}

/// Tab Hẹn giờ lúc notch mở, cả khối căn giữa. Chưa chạy: chọn Hẹn giờ / Pomodoro; vòng là chỗ chọn số phút (− / +
/// hai bên). Hẹn giờ: các mốc bấm là chạy ngay, nút bắt đầu số phút đang chọn. Pomodoro: phút nghỉ, bắt đầu, số phiên
/// hôm nay. Đang chạy: đồng hồ, giờ xong, tạm dừng, (+1 / +5 hoặc bỏ qua pha), huỷ; Pomodoro có chấm phiên.
struct NotchTimerView: View {
    let timer: NotchTimer

    var body: some View {
        HStack(spacing: 24) {
            Spacer(minLength: 0)
            if timer.isActive { running } else { idle }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .onAppear { timer.refreshToday() }
    }

    // MARK: Đang chạy

    @ViewBuilder private var running: some View {
        ZStack {
            TimerRing(state: timer.state, lineWidth: 5, color: timer.tint).frame(width: 92, height: 92)
            clock
        }
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(runningTitle).font(.system(size: 14, weight: .semibold))
                if let sub = runningSubtitle {
                    Text(sub).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
            }
            HStack(spacing: 6) {
                pill(isPaused ? L("Tiếp tục", "Resume") : L("Tạm dừng", "Pause"),
                     symbol: isPaused ? "play.fill" : "pause.fill") { isPaused ? timer.resume() : timer.pause() }
                if timer.phase != nil {
                    pill(L("Bỏ qua", "Skip"), symbol: "forward.end.fill") { timer.skipPhase() }
                } else {
                    pill("+1") { timer.add(minutes: 1) }
                    pill("+5") { timer.add(minutes: 5) }
                }
                pill(timer.phase != nil ? L("Dừng", "Stop") : L("Huỷ", "Cancel"), symbol: "xmark") { timer.cancel() }
            }
            if let p = timer.phase { sessionDots(p) }
        }
    }

    private var runningTitle: String {
        if isPaused { return L("Đang tạm dừng", "Paused") }
        switch timer.phase {
        case .focus(let n): return L("Tập trung · phiên \(n)/\(Pomodoro.sessionsPerSet)", "Focus · session \(n)/\(Pomodoro.sessionsPerSet)")
        case .shortBreak: return L("Nghỉ ngắn", "Short break")
        case .longBreak: return L("Nghỉ dài", "Long break")
        case nil: return L("Hẹn \(TimerMath.duration(total))", "\(TimerMath.duration(total)) timer")
        }
    }

    /// "Xong lúc 15:42", Pomodoro thêm "· hôm nay 3 phiên".
    private var runningSubtitle: String? {
        var parts: [String] = []
        if case .running(let end, _) = timer.state { parts.append(L("Xong lúc \(Self.hhmm(end))", "Done at \(Self.hhmm(end))")) }
        if timer.phase != nil { parts.append(L("hôm nay \(timer.todaySessions) phiên", "\(timer.todaySessions) today")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Bốn chấm của vòng: đã xong thì đầy, phiên đang tập trung thì viền.
    private func sessionDots(_ p: Pomodoro.Phase) -> some View {
        let done = Pomodoro.completed(in: p)
        return HStack(spacing: 6) {
            ForEach(1...Pomodoro.sessionsPerSet, id: \.self) { i in
                Circle()
                    .fill(i <= done ? ZTheme.orange.light : .white.opacity(0.12))
                    .overlay(Circle().strokeBorder(ZTheme.orange.light, lineWidth: p == .focus(i) ? 1.5 : 0))
                    .frame(width: 8, height: 8)
            }
        }
    }

    // MARK: Chưa chạy

    @ViewBuilder private var idle: some View {
        if timer.mode == .timer {
            dial(timer.customMinutes, caption: L("phút", "min")) { timer.customMinutes = $0 }
        } else {
            dial(timer.focusMinutes, caption: L("phút tập trung", "min focus")) { timer.focusMinutes = $0 }
        }
        VStack(alignment: .leading, spacing: 10) {
            modePicker
            if timer.mode == .timer {
                HStack(spacing: 6) {
                    ForEach(NotchTimer.presets, id: \.self) { m in
                        pill("\(Int(m))") { timer.start(minutes: m) }
                    }
                }
                HStack(spacing: 10) {
                    startButton(L("Bắt đầu \(TimerMath.duration(Double(timer.customMinutes) * 60))",
                                  "Start \(TimerMath.duration(Double(timer.customMinutes) * 60))")) {
                        timer.start(minutes: Double(timer.customMinutes))
                    }
                    Text(L("hết giờ notch báo và phát chuông", "the notch alerts and chimes when done"))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                }
            } else {
                HStack(spacing: 8) {
                    Text(L("Nghỉ", "Break")).font(.system(size: 12, weight: .semibold))
                    smallStep("minus", enabled: timer.breakMinutes > 1) { timer.breakMinutes -= 1 }
                    Text(L("\(timer.breakMinutes) phút", "\(timer.breakMinutes) min"))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .frame(minWidth: 46)
                    smallStep("plus", enabled: timer.breakMinutes < 30) { timer.breakMinutes += 1 }
                    Text(L("· nghỉ dài \(Pomodoro.longBreakMinutes) phút sau \(Pomodoro.sessionsPerSet) phiên",
                           "· \(Pomodoro.longBreakMinutes) min long break after \(Pomodoro.sessionsPerSet)"))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                }
                HStack(spacing: 10) {
                    startButton(L("Bắt đầu Pomodoro", "Start Pomodoro")) { timer.startPomodoro() }
                    Text(L("Hôm nay \(timer.todaySessions) phiên", "\(timer.todaySessions) sessions today"))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }

    /// Hẹn giờ / Pomodoro.
    private var modePicker: some View {
        HStack(spacing: 2) {
            modeButton(.timer, L("Hẹn giờ", "Timer"))
            modeButton(.pomodoro, "Pomodoro")
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.08)))
    }

    private func modeButton(_ m: NotchTimer.Mode, _ title: String) -> some View {
        let on = timer.mode == m
        return Button { withAnimation(.easeOut(duration: 0.15)) { timer.mode = m } } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(on ? Color.black.opacity(0.85) : .white.opacity(0.65))
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Capsule().fill(on ? ZTheme.orange.light : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func startButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "play.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(ZTheme.orange.light))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Chọn số phút: vòng sáng theo số phút trên mặt 60 phút, − / + hai bên.
    private func dial(_ minutes: Int, caption: String, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            stepButton("minus", enabled: minutes > 1) { set(TimerMath.step(minutes, up: false)) }
            ZStack {
                TimerRing(state: .idle, lineWidth: 5, idleFraction: TimerMath.dialFraction(minutes: minutes))
                    .frame(width: 92, height: 92)
                VStack(spacing: 0) {
                    Text("\(minutes)")
                        .font(.system(size: 26, weight: .bold).monospacedDigit())
                        .contentTransition(.numericText())
                    Text(caption).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                }
            }
            stepButton("plus", enabled: minutes < 180) { set(TimerMath.step(minutes, up: true)) }
        }
    }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { action() } } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func smallStep(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private var isPaused: Bool {
        if case .paused = timer.state { return true }
        return false
    }

    private var total: TimeInterval {
        switch timer.state {
        case .running(_, let t), .paused(_, let t): t
        case .idle: 0
        }
    }

    @ViewBuilder private var clock: some View {
        switch timer.state {
        case .running(let end, _):
            Text(timerInterval: Date()...max(end, Date()), countsDown: true)
                .font(.system(size: 17, weight: .bold).monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: 70)
        case .paused(let remaining, _):
            Text(TimerMath.clock(remaining)).font(.system(size: 17, weight: .bold).monospacedDigit()).opacity(0.6)
        case .idle:
            Image(systemName: "timer").font(.system(size: 26, weight: .semibold)).foregroundStyle(ZTheme.orange.light)
        }
    }

    private func pill(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)) }
                Text(title)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(.white.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
