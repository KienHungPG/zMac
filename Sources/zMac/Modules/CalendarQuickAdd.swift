import Foundation

// Thêm nhanh vào Lịch / Lời nhắc bằng câu tự nhiên: "gọi mẹ 6h chiều", "họp 15:30 mai", "nộp báo cáo 20/12",
// "call mum 6pm tomorrow". Tiếng Việt có dấu hay không dấu đều đọc; phần còn sót (tháng viết bằng chữ tiếng Anh…)
// nhờ NSDataDetector. Hàm thuần: ngày giờ vào / ra là số (test không import được Foundation), có test.
//
// Chữ dễ nhầm khi bỏ dấu: "tôi" / "tối", "một" / "mốt", "thử" / "thứ", "món" / "mon". Chỗ nào nhầm được thì chỉ
// nhận đúng chữ có dấu (hoặc đúng chữ không dấu người dùng gõ), và "mai" sau anh / chị / em… là tên người.

enum QuickAdd {
    struct Day: Equatable, Comparable {
        var year: Int
        var month: Int
        var day: Int

        static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
    }

    struct Time: Equatable {
        var hour: Int
        var minute: Int
    }

    struct Result: Equatable {
        var title: String
        /// nil = câu không nói ngày giờ.
        var day: Day?
        /// nil = cả ngày (sự kiện) / không hẹn giờ (lời nhắc).
        var time: Time?
    }

    /// `today`, `now`: ngày giờ hiện tại theo lịch của máy (truyền vào để test được).
    static func parse(_ text: String, today: Day, now: Time) -> Result {
        var s = Scanner(text)
        var day: Day?
        var time: Time?
        // Có buổi (chiều, tối, pm…) thì không đoán sáng / chiều nữa.
        var explicitPeriod = false

        // MARK: Giờ (trước ngày: "6h chiều mai", "tối nay")

        // 6pm, 6:30 pm
        if let g = s.take(#"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)(?![\p{L}])"#, check: { g in
            hourOK(g[1], max: 12) && minuteOK(g[2]) }) {
            time = Time(hour: period(hour: Int(g[1]!)!, g[3]!.hasPrefix("p") ? "pm" : "am"), minute: Int(g[2] ?? "0")!)
            explicitPeriod = true
        }
        // 15:30, 6:00 chiều
        if time == nil, let g = s.take(#"\b(\d{1,2}):(\d{2})\b(?:\s*(sang|trua|chieu|toi|dem))?"#, check: { g in
            hourOK(g[1], max: 23) && minuteOK(g[2]) }) {
            time = Time(hour: period(hour: Int(g[1]!)!, g[3]), minute: Int(g[2]!)!)
            explicitPeriod = g[3] != nil
        }
        // 6h, 6h30, 15h, 9 giờ, 9 giờ 30 phút, 9 giờ rưỡi, 2g; kèm buổi nếu có
        if time == nil, let g = s.take(#"\b(\d{1,2})\s*(?:h|g|gio)(?:\s*(\d{1,2}|ruoi)(?:\s*(?:p|phut))?)?(?:\s+(sang|trua|chieu|toi|dem))?(?![\p{L}\p{N}])"#,
                                       check: { g in hourOK(g[1], max: 24) && (g[2] == "ruoi" || minuteOK(g[2])) }) {
            let minute = g[2] == "ruoi" ? 30 : Int(g[2] ?? "0")!
            time = Time(hour: period(hour: Int(g[1]!)! % 24, g[3]), minute: minute)
            explicitPeriod = g[3] != nil
        }
        // 6 chiều, 7 tối
        if time == nil, let g = s.take(#"\b(\d{1,2})\s+(sang|trua|chieu|toi|dem)\b"#, check: { g in hourOK(g[1], max: 12) }) {
            time = Time(hour: period(hour: Int(g[1]!)!, g[2]), minute: 0)
            explicitPeriod = true
        }
        // "tối nay", "sáng mai": buổi + ngày. "tôi mai" (nhắc tôi mai…) không phải "tối mai": "toi" không dấu không nhận.
        if let g = s.take(#"(?<![\p{L}])(sáng|trưa|chiều|tối|đêm|sang|trua|chieu|dem)\s+(nay|mai)\b"#, accents: true) {
            let p = fold(g[1]!)
            if time == nil {
                time = defaultTime(p)
                explicitPeriod = true
            }
            day = add(today, g[2] == "mai" ? 1 : 0)
        }
        if let g = s.take(#"\b(tonight|this evening|this morning|this afternoon)\b"#) {
            if time == nil {
                time = defaultTime(g[1] == "this morning" ? "sang" : g[1] == "this afternoon" ? "chieu" : "toi")
                explicitPeriod = true
            }
            day = day ?? today
        }

        // MARK: Ngày

        // 20/12, 20/12/2026, 20-12 (không nhận dấu chấm: "6.30" là giờ)
        if day == nil, let g = s.take(#"\b(\d{1,2})[/\-](\d{1,2})(?:[/\-](\d{2,4}))?\b"#, check: { g in
            dayMonth(Int(g[1]!)!, Int(g[2]!)!, g[3], today: today) != nil }) {
            day = dayMonth(Int(g[1]!)!, Int(g[2]!)!, g[3], today: today)
        }
        // 20 tháng 12, ngày 20 tháng 12
        if day == nil, let g = s.take(#"\b(?:ngay\s+)?(\d{1,2})\s+thang\s+(\d{1,2})(?:\s+nam\s+(\d{4}))?\b"#, check: { g in
            dayMonth(Int(g[1]!)!, Int(g[2]!)!, g[3], today: today) != nil }) {
            day = dayMonth(Int(g[1]!)!, Int(g[2]!)!, g[3], today: today)
        }
        // ngày 25 (tháng này, qua rồi thì tháng sau)
        if day == nil, let g = s.take(#"\bngay\s+(\d{1,2})\b"#, check: { g in (1...31).contains(Int(g[1]!)!) }) {
            day = dayOfMonth(Int(g[1]!)!, today: today)
        }
        // thứ 3, thứ ba, chủ nhật, CN, T5; kèm "tuần sau" thì là ngày đó của tuần sau
        if day == nil, let g = s.take(#"(?<![\p{L}])(?:(thứ|thu)\s*(2|3|4|5|6|7|hai|ba|tư|tu|năm|nam|sáu|sau|bảy|bay)|(chủ\s*nhật|chu\s*nhat|cn)|t([2-7]))(?![\p{L}\p{N}])(?:\s+(tuần|tuan)\s+(sau|tới|toi))?"#,
                                      accents: true) {
            let w: Int
            if g[3] != nil {
                w = 1
            } else if let t = g[4] {
                w = Int(t)!
            } else {
                w = weekdayNumber(fold(g[2]!))
            }
            day = weekdayDay(w, nextWeek: g[5] != nil, today: today)
        }
        // next friday, friday
        if day == nil, let g = s.take(#"\b(next\s+)?(sunday|monday|tuesday|tues|wednesday|wed|thursday|thurs|thur|friday|fri|saturday)\b"#) {
            let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            let w = (names.firstIndex { g[2]!.hasPrefix($0) } ?? 0) + 1
            day = weekdayDay(w, nextWeek: g[1] != nil, today: today)
        }
        // hôm nay, ngày mai, mai, mốt, ngày kia, today, tomorrow
        if day == nil, s.take(#"\b(day after tomorrow)\b"#) != nil { day = add(today, 2) }
        if day == nil, s.take(#"\b(hom nay|today)\b"#) != nil { day = today }
        if day == nil, s.take(#"\b(ngay mai|tomorrow|tmrw|tmr)\b"#) != nil { day = add(today, 1) }
        if day == nil, s.take(#"\bmai\b"#, check: { _ in true }, context: { before in !personWords.contains(before) }) != nil {
            day = add(today, 1)
        }
        if day == nil, s.take(#"(?<![\p{L}])(mốt|ngày mốt|ngày kia|ngay kia)(?![\p{L}])"#, accents: true) != nil { day = add(today, 2) }
        if day == nil, s.take(#"\b(tuan\s+(?:sau|toi)|next\s+week)\b"#) != nil { day = add(today, 7) }

        // MARK: Phần còn sót: NSDataDetector (tháng bằng chữ tiếng Anh: "Dec 20", "January 5")

        if day == nil || time == nil, let found = s.detect() {
            if day == nil { day = found.day }
            if time == nil, let t = found.time {
                time = t
                explicitPeriod = true
            }
        }

        // MARK: Chỉ có giờ: hôm nay. Giờ đã qua: 1–7 giờ thì đoán chiều tối (6h lúc 15:00 → 18:00, ít ai hẹn 1–7 giờ
        // sáng), còn lại (8–11 giờ thường là buổi sáng thật: "standup 9:15") thì mai.

        if var t = time, day == nil {
            let nowMin = now.hour * 60 + now.minute
            if t.hour * 60 + t.minute > nowMin {
                day = today
            } else if !explicitPeriod, (1...7).contains(t.hour), (t.hour + 12) * 60 + t.minute > nowMin {
                t.hour += 12
                time = t
                day = today
            } else {
                day = add(today, 1)
            }
        }
        return Result(title: s.title(), day: day, time: time)
    }

    // MARK: - Giờ

    private static func hourOK(_ s: String?, max: Int) -> Bool {
        guard let s, let h = Int(s) else { return false }
        return (0...max).contains(h)
    }

    private static func minuteOK(_ s: String?) -> Bool {
        guard let s else { return true }
        guard let m = Int(s) else { return false }
        return (0...59).contains(m)
    }

    /// Đổi giờ 12 tiếng theo buổi (chữ không dấu): chiều / tối / pm thêm 12, đêm 8–11 giờ thêm 12, 12 giờ sáng / am là 0.
    static func period(hour h: Int, _ p: String?) -> Int {
        guard let p = p.map(fold) else { return h }
        switch p {
        case "am", "sang": return h == 12 ? 0 : h
        case "pm", "chieu", "toi": return h < 12 ? h + 12 : h
        case "trua": return h <= 3 ? h + 12 : h
        case "dem": return h == 12 ? 0 : (8...11).contains(h) ? h + 12 : h
        default: return h
        }
    }

    /// Buổi không kèm giờ: sáng 9:00, trưa 12:00, chiều 15:00, tối 19:00, đêm 22:00.
    private static func defaultTime(_ p: String) -> Time {
        switch p {
        case "sang": Time(hour: 9, minute: 0)
        case "trua": Time(hour: 12, minute: 0)
        case "chieu": Time(hour: 15, minute: 0)
        case "dem": Time(hour: 22, minute: 0)
        default: Time(hour: 19, minute: 0)
        }
    }

    // MARK: - Ngày

    private static let gregorian: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .current
        return c
    }()

    private static func date(_ d: Day) -> Date? {
        gregorian.date(from: DateComponents(year: d.year, month: d.month, day: d.day))
    }

    private static func day(_ date: Date) -> Day {
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return Day(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1)
    }

    static func add(_ d: Day, _ n: Int) -> Day {
        guard let base = date(d), let next = gregorian.date(byAdding: .day, value: n, to: base) else { return d }
        return day(next)
    }

    /// 1 = Chủ nhật … 7 = Thứ bảy (như Calendar). "Thứ 3" của người Việt là 3.
    static func weekday(_ d: Day) -> Int {
        guard let base = date(d) else { return 1 }
        return gregorian.component(.weekday, from: base)
    }

    private static func weekdayNumber(_ word: String) -> Int {
        switch word {
        case "hai": 2
        case "ba": 3
        case "tu": 4
        case "nam": 5
        case "sau": 6
        case "bay": 7
        default: Int(word) ?? 2
        }
    }

    /// Thứ `w` sắp tới (không tính hôm nay). `nextWeek`: thứ `w` của tuần sau, tuần bắt đầu từ thứ Hai.
    private static func weekdayDay(_ w: Int, nextWeek: Bool, today: Day) -> Day {
        let t = weekday(today)
        if nextWeek {
            let mondayBased = { (x: Int) in (x + 5) % 7 }   // thứ Hai = 0 … Chủ nhật = 6
            return add(today, 7 - mondayBased(t) + mondayBased(w))
        }
        let d = (w - t + 7) % 7
        return add(today, d == 0 ? 7 : d)
    }

    /// Ngày / tháng (năm nếu có). Không có năm: năm nay, qua rồi thì năm sau. Tháng > 12 mà ngày ≤ 12: người dùng gõ
    /// kiểu Mỹ (tháng / ngày), đổi chỗ.
    private static func dayMonth(_ a: Int, _ b: Int, _ y: String?, today: Day) -> Day? {
        var (d, m) = (a, b)
        if m > 12 && d <= 12 { (d, m) = (m, d) }
        guard (1...12).contains(m), (1...31).contains(d) else { return nil }
        if let y, var year = Int(y) {
            if year < 100 { year += 2000 }
            let r = Day(year: year, month: m, day: d)
            return valid(r) ? r : nil
        }
        var r = Day(year: today.year, month: m, day: d)
        if r < today { r.year += 1 }
        return valid(r) ? r : nil
    }

    /// "Ngày 25": tháng này, qua rồi thì tháng sau (bỏ tháng không có ngày đó).
    private static func dayOfMonth(_ d: Int, today: Day) -> Day? {
        var (y, m) = (today.year, today.month)
        if d < today.day { m += 1 }
        for _ in 0..<3 {
            if m > 12 { (y, m) = (y + 1, 1) }
            let r = Day(year: y, month: m, day: d)
            if valid(r) { return r }
            m += 1
        }
        return nil
    }

    private static func valid(_ d: Day) -> Bool {
        guard let x = date(d) else { return false }
        return day(x) == d
    }

    // MARK: - Chữ

    /// Chữ thường, bỏ dấu, đ → d.
    static func fold(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "đ", with: "d").folding(options: .diacriticInsensitive, locale: nil)
    }

    /// Từ đứng trước "mai" thì "Mai" là tên người, không phải ngày mai.
    private static let personWords: Set<String> = ["anh", "chi", "em", "co", "chu", "bac", "ong", "ba", "ban", "thay",
                                                   "di", "cau", "mo", "be", "con", "voi", "goi", "nhan", "gap", "cho"]

    /// Từ nối bỏ khỏi tên khi đứng ngay trước phần ngày giờ ("họp lúc 15:30" → "Họp").
    fileprivate static let fillers: Set<String> = ["luc", "vao", "at", "on", "by", "ngay", "hoi"]

    // MARK: - Dò chữ

    fileprivate struct Scanner {
        let original: [Character]
        /// Cùng số ký tự với `original`: chữ thường, bỏ dấu / chữ thường, giữ dấu.
        let folded: String
        let lower: String
        var used: [Bool]

        init(_ text: String) {
            original = Array(text)
            folded = String(original.map { c in
                let f = QuickAdd.fold(String(c))
                return f.count == 1 ? Character(f) : c
            })
            lower = String(original.map { c in
                let l = String(c).lowercased()
                return l.count == 1 ? Character(l) : c
            })
            used = Array(repeating: false, count: original.count)
        }

        /// Khớp đầu tiên chưa dùng (trên chữ bỏ dấu, hoặc chữ giữ dấu nếu `accents`) thoả `check` và `context`
        /// (từ đứng ngay trước, đã bỏ dấu). Trả về các nhóm (nhóm 0 là cả cụm), đánh dấu đã dùng, kèm từ nối đứng trước.
        mutating func take(_ pattern: String, accents: Bool = false, check: ([String?]) -> Bool = { _ in true },
                           context: (String) -> Bool = { _ in true }) -> [String?]? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let hay = accents ? lower : folded
            for m in re.matches(in: hay, range: NSRange(hay.startIndex..., in: hay)) {
                guard let r = Range(m.range, in: hay) else { continue }
                let a = hay.distance(from: hay.startIndex, to: r.lowerBound)
                let b = hay.distance(from: hay.startIndex, to: r.upperBound)
                guard a < b, !used[a..<b].contains(true) else { continue }
                let groups: [String?] = (0..<m.numberOfRanges).map { i in
                    Range(m.range(at: i), in: hay).map { String(hay[$0]) }
                }
                guard check(groups), context(word(before: a)) else { continue }
                mark(a..<b)
                return groups
            }
            return nil
        }

        /// NSDataDetector trên phần chưa dùng, chỉ cho tiếng Anh: nó đọc tiếng Việt kiểu bỏ dấu ("thử 2" thành thứ Hai),
        /// nên bỏ khớp có chữ ngoài ASCII; bỏ cả khớp không có chữ cái (số trơn) để không bắt nhầm "phòng 2".
        mutating func detect() -> (day: Day, time: Time?)? {
            let rest = String(original.indices.map { used[$0] ? " " : original[$0] })
            guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
            for m in det.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                guard let date = m.date, let r = Range(m.range, in: rest) else { continue }
                let text = String(rest[r])
                guard text.contains(where: \.isLetter), text.allSatisfy(\.isASCII) else { continue }
                let a = rest.distance(from: rest.startIndex, to: r.lowerBound)
                let b = rest.distance(from: rest.startIndex, to: r.upperBound)
                mark(a..<b)
                let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let day = Day(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1)
                // NSDataDetector cho ngày không giờ là 12:00: chỉ lấy giờ khi chữ có giờ thật.
                let timed = text.range(of: #"\d\s*(:|am|pm|a\.m|p\.m)|noon|midnight"#, options: [.regularExpression, .caseInsensitive]) != nil
                return (day, timed ? Time(hour: c.hour ?? 0, minute: c.minute ?? 0) : nil)
            }
            return nil
        }

        /// Từ đứng ngay trước vị trí `i` (bỏ dấu, chữ thường).
        private func word(before i: Int) -> String {
            let chars = Array(folded)
            var j = i - 1
            while j >= 0, chars[j] == " " { j -= 1 }
            var k = j
            while k >= 0, chars[k].isLetter { k -= 1 }
            return j > k ? String(chars[(k + 1)...j]) : ""
        }

        /// Đánh dấu đã dùng, kèm một từ nối ("lúc", "vào", "at"…) đứng ngay trước.
        private mutating func mark(_ r: Range<Int>) {
            for i in r { used[i] = true }
            let chars = Array(folded)
            var j = r.lowerBound - 1
            while j >= 0, chars[j] == " " { j -= 1 }
            var k = j
            while k >= 0, chars[k].isLetter { k -= 1 }
            guard j > k, QuickAdd.fillers.contains(String(chars[(k + 1)...j])) else { return }
            for i in (k + 1)...j { used[i] = true }
        }

        /// Phần chưa dùng: gộp khoảng trắng, bỏ dấu câu và từ nối ở hai đầu, viết hoa chữ đầu.
        func title() -> String {
            let rest = String(original.indices.map { used[$0] ? " " : original[$0] })
            var words = rest.split(whereSeparator: \.isWhitespace).map(String.init)
            let trim = CharacterSet(charactersIn: ",.;:-–—")
            words = words.map { $0.trimmingCharacters(in: trim) }.filter { !$0.isEmpty }
            while let w = words.last, QuickAdd.fillers.contains(QuickAdd.fold(w)) { words.removeLast() }
            while let w = words.first, QuickAdd.fillers.contains(QuickAdd.fold(w)) { words.removeFirst() }
            let t = words.joined(separator: " ")
            return t.prefix(1).uppercased() + t.dropFirst()
        }
    }
}
