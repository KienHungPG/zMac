import Testing
@testable import zMac

// Hẹn giờ trên notch: chữ ngắn lúc thu gọn, lúc đổi chữ, vòng còn lại, đồng hồ lúc mở.
// Không import Foundation (xem NowPlayingAdapterTests): chỉ dùng số giây.

private func close(_ a: [Double], _ b: [Double]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-9 }
}

@Test func shortLabelRoundsMinutesUp() {
    #expect(TimerMath.shortLabel(1500) == "25m")
    #expect(TimerMath.shortLabel(1440.5) == "25m")
    #expect(TimerMath.shortLabel(1440) == "24m")
    // Phút cuối vẫn là "1m", không nhảy về 0 khi còn giây.
    #expect(TimerMath.shortLabel(30) == "1m")
    #expect(TimerMath.shortLabel(0) == "0m")
    #expect(TimerMath.shortLabel(-5) == "0m")
}

@Test func labelChangesRightAfterEachWholeMinute() {
    // Còn 2:30: chữ đổi sau 30 s (còn 2:00 → "2m") và sau 90 s (còn 1:00 → "1m").
    #expect(close(TimerMath.labelChangeDelays(remaining: 150), [30.05, 90.05]))
    // Dưới một phút: không còn lần đổi nào (giữ "1m" tới lúc hết giờ).
    #expect(TimerMath.labelChangeDelays(remaining: 59).isEmpty)
    #expect(TimerMath.labelChangeDelays(remaining: 0).isEmpty)
    // Mỗi phút đúng một lần, tăng dần.
    let d = TimerMath.labelChangeDelays(remaining: 25 * 60)
    #expect(d.count == 25)
    #expect(zip(d, d.dropFirst()).allSatisfy { $0 < $1 })
}

@Test func ringFractionStaysInRange() {
    #expect(TimerMath.fraction(remaining: 30, total: 60) == 0.5)
    #expect(TimerMath.fraction(remaining: 90, total: 60) == 1)
    #expect(TimerMath.fraction(remaining: -1, total: 60) == 0)
    #expect(TimerMath.fraction(remaining: 10, total: 0) == 0)
}

@Test func clockFormatsMinutesAndHours() {
    #expect(TimerMath.clock(65) == "1:05")
    #expect(TimerMath.clock(64.2) == "1:05")
    #expect(TimerMath.clock(1445) == "24:05")
    #expect(TimerMath.clock(3725) == "1:02:05")
    #expect(TimerMath.clock(0) == "0:00")
}

@Test func dialStepsByOneUnderTenThenByFive() {
    #expect(TimerMath.step(5, up: true) == 6)
    #expect(TimerMath.step(9, up: true) == 10)
    #expect(TimerMath.step(10, up: true) == 15)
    #expect(TimerMath.step(20, up: true) == 25)
    // Số lẻ (từ trước) về mốc 5 kế tiếp.
    #expect(TimerMath.step(12, up: true) == 15)
    #expect(TimerMath.step(12, up: false) == 10)
    #expect(TimerMath.step(15, up: false) == 10)
    #expect(TimerMath.step(10, up: false) == 9)
    // Giới hạn 1…180.
    #expect(TimerMath.step(1, up: false) == 1)
    #expect(TimerMath.step(180, up: true) == 180)
}

@Test func dialFillsOneRingPerHour() {
    #expect(TimerMath.dialFraction(minutes: 15) == 0.25)
    #expect(TimerMath.dialFraction(minutes: 60) == 1)
    #expect(TimerMath.dialFraction(minutes: 90) == 1)
}

// MARK: Pomodoro

@Test func pomodoroRunsFourFocusSessionsThenLongBreak() {
    var phases: [Pomodoro.Phase] = [.focus(1)]
    while let next = Pomodoro.next(after: phases.last!) { phases.append(next) }
    #expect(phases == [.focus(1), .shortBreak(1), .focus(2), .shortBreak(2), .focus(3), .shortBreak(3), .focus(4), .longBreak])
}

@Test func pomodoroPhaseLengthsAndDots() {
    #expect(Pomodoro.minutes(.focus(2), focus: 25, shortBreak: 5) == 25)
    #expect(Pomodoro.minutes(.shortBreak(2), focus: 25, shortBreak: 5) == 5)
    #expect(Pomodoro.minutes(.longBreak, focus: 25, shortBreak: 5) == Pomodoro.longBreakMinutes)
    // Chấm: phiên đang tập trung chưa tính, đang nghỉ thì phiên vừa rồi đã xong.
    #expect(Pomodoro.completed(in: .focus(1)) == 0)
    #expect(Pomodoro.completed(in: .shortBreak(2)) == 2)
    #expect(Pomodoro.completed(in: .longBreak) == 4)
    #expect(Pomodoro.isFocus(.focus(3)))
    #expect(!Pomodoro.isFocus(.shortBreak(3)))
}
