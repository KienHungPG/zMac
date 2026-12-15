import Testing
@testable import zMac

// Thêm nhanh vào Lịch bằng câu tự nhiên. Hôm nay giả định là thứ Ba 15/12/2026.
// Không import Foundation (xem NowPlayingAdapterTests): ngày giờ là số.

private let today = QuickAdd.Day(year: 2026, month: 12, day: 15)

private func parse(_ text: String, at hour: Int = 10, _ minute: Int = 0) -> QuickAdd.Result {
    QuickAdd.parse(text, today: today, now: QuickAdd.Time(hour: hour, minute: minute))
}

private func day(_ d: Int, _ m: Int = 12, _ y: Int = 2026) -> QuickAdd.Day { QuickAdd.Day(year: y, month: m, day: d) }
private func time(_ h: Int, _ m: Int = 0) -> QuickAdd.Time { QuickAdd.Time(hour: h, minute: m) }

@Test func todayIsTuesday() {
    #expect(QuickAdd.weekday(today) == 3)
}

// MARK: Giờ

@Test func vietnameseHourWithPeriod() {
    #expect(parse("gọi mẹ 6h chiều") == .init(title: "Gọi mẹ", day: day(15), time: time(18)))
    // Không dấu cũng đọc được.
    #expect(parse("goi me 6h chieu") == .init(title: "Goi me", day: day(15), time: time(18)))
    #expect(parse("gọi chị Mai 8h tối") == .init(title: "Gọi chị Mai", day: day(15), time: time(20)))
    #expect(parse("đón con 9 giờ rưỡi", at: 8) == .init(title: "Đón con", day: day(15), time: time(9, 30)))
    #expect(parse("họp 14h30") == .init(title: "Họp", day: day(15), time: time(14, 30)))
}

@Test func englishTimes() {
    #expect(parse("call mum 6pm") == .init(title: "Call mum", day: day(15), time: time(18)))
    #expect(parse("dentist tomorrow 9am") == .init(title: "Dentist", day: day(16), time: time(9)))
    #expect(parse("standup 9:15") == .init(title: "Standup", day: day(16), time: time(9, 15)))
}

@Test func hourAlreadyPassedGuessesEveningThenTomorrow() {
    // 15:00 mà gõ "6h": 6 giờ sáng đã qua, 18:00 còn kịp.
    #expect(parse("chạy bộ 6h", at: 15) == .init(title: "Chạy bộ", day: day(15), time: time(18)))
    // Đã nói "sáng" thì không đoán: sáng mai.
    #expect(parse("chạy bộ 6h sáng", at: 15) == .init(title: "Chạy bộ", day: day(16), time: time(6)))
    // 22:00 thì 18:00 cũng qua rồi: mai.
    #expect(parse("chạy bộ 6h", at: 22) == .init(title: "Chạy bộ", day: day(16), time: time(6)))
}

@Test func periodWithDayWord() {
    #expect(parse("uống thuốc tối nay") == .init(title: "Uống thuốc", day: day(15), time: time(19)))
    #expect(parse("tập gym sáng mai") == .init(title: "Tập gym", day: day(16), time: time(9)))
    #expect(parse("họp 7h tối mai") == .init(title: "Họp", day: day(16), time: time(19)))
}

// MARK: Ngày

@Test func relativeDays() {
    #expect(parse("họp lúc 15:30 mai") == .init(title: "Họp", day: day(16), time: time(15, 30)))
    #expect(parse("đi siêu thị ngày mai") == .init(title: "Đi siêu thị", day: day(16), time: nil))
    #expect(parse("sửa xe mốt") == .init(title: "Sửa xe", day: day(17), time: nil))
    #expect(parse("dọn nhà hôm nay") == .init(title: "Dọn nhà", day: day(15), time: nil))
}

@Test func weekdays() {
    // Thứ 3 hôm nay thì là thứ 3 tuần sau.
    #expect(parse("họp thứ 3 lúc 9:00") == .init(title: "Họp", day: day(22), time: time(9)))
    #expect(parse("họp thứ năm") == .init(title: "Họp", day: day(17), time: nil))
    #expect(parse("họp thứ 5 tuần sau") == .init(title: "Họp", day: day(24), time: nil))
    #expect(parse("đi chùa chủ nhật") == .init(title: "Đi chùa", day: day(20), time: nil))
    #expect(parse("nộp bài T6") == .init(title: "Nộp bài", day: day(18), time: nil))
    #expect(parse("lunch friday") == .init(title: "Lunch", day: day(18), time: nil))
}

@Test func explicitDates() {
    #expect(parse("nộp báo cáo 20/12") == .init(title: "Nộp báo cáo", day: day(20), time: nil))
    // Ngày đã qua trong năm: năm sau.
    #expect(parse("nộp thuế 5/1") == .init(title: "Nộp thuế", day: day(5, 1, 2027), time: nil))
    #expect(parse("họp 20/12 lúc 14h") == .init(title: "Họp", day: day(20), time: time(14)))
    #expect(parse("đi khám 20 tháng 1") == .init(title: "Đi khám", day: day(20, 1, 2027), time: nil))
    #expect(parse("sinh nhật mẹ ngày 25") == .init(title: "Sinh nhật mẹ", day: day(25), time: nil))
    // Ngày 10 tháng này đã qua: tháng sau.
    #expect(parse("trả sách ngày 10") == .init(title: "Trả sách", day: day(10, 1, 2027), time: nil))
}

@Test func englishMonthNamesViaDataDetector() {
    let r = parse("dentist Jan 5")
    #expect(r.title == "Dentist")
    #expect(r.day?.month == 1)
    #expect(r.day?.day == 5)
    #expect(r.time == nil)
}

// MARK: Chữ dễ nhầm

@Test func lookalikeWordsAreNotDates() {
    // "tôi" không phải "tối", "Mai" sau "chị" là tên người.
    #expect(parse("nhắc tôi mai gọi mẹ") == .init(title: "Nhắc tôi gọi mẹ", day: day(16), time: nil))
    #expect(parse("gặp chị Mai") == .init(title: "Gặp chị Mai", day: nil, time: nil))
    // "một" không phải "mốt", "thử" không phải "thứ", "món" không phải "Monday".
    #expect(parse("họp một tiếng") == .init(title: "Họp một tiếng", day: nil, time: nil))
    #expect(parse("thử 2 lần") == .init(title: "Thử 2 lần", day: nil, time: nil))
    #expect(parse("ăn món phở") == .init(title: "Ăn món phở", day: nil, time: nil))
    // Số trơn không phải ngày, "2 gói" không phải 2 giờ.
    #expect(parse("mua 2 gói mì") == .init(title: "Mua 2 gói mì", day: nil, time: nil))
}

@Test func noDateKeepsWholeText() {
    #expect(parse("đi chợ") == .init(title: "Đi chợ", day: nil, time: nil))
    #expect(parse("  mua sữa,  ") == .init(title: "Mua sữa", day: nil, time: nil))
}
