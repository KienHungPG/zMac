import AppKit
import EventKit
import Observation
import SwiftUI

// Lịch trên notch (tab Lịch): lưới cả tháng, chấm ngày có sự kiện, việc trong ngày (sự kiện kèm nút vào họp, lời nhắc),
// ô Thêm nhanh. Đọc từ app Lịch / Lời nhắc qua EventKit (mọi tài khoản đã thêm: iCloud, Google, Exchange); chỉ ghi khi
// người dùng thêm hay đánh dấu xong, không gửi đi đâu.
// Không timer: chỉ đọc khi notch mở và đang thấy tab Lịch; lịch đổi (EKEventStoreChanged) hay qua ngày mới
// (NSCalendarDayChanged) lúc notch đóng thì chỉ đánh dấu, lần mở sau mới đọc lại.

// MARK: - Hàm thuần (có test)

/// Link họp trong sự kiện (URL, địa điểm, ghi chú).
enum MeetingLink {
    struct Found: Equatable {
        var url: String
        var service: String
    }

    private static let patterns: [(service: String, regex: String)] = [
        ("Meet", #"https://meet\.google\.com/[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}"#),
        ("Zoom", #"https://(?:[a-z0-9-]+\.)?zoom\.us/(?:j|my|w|s)/[A-Za-z0-9?=&._/-]+"#),
        ("Teams", #"https://teams\.(?:microsoft|live)\.com/(?:l/meetup-join|meet)/[A-Za-z0-9%._~:/?#\[\]@!$&'()*+,;=-]+"#),
        ("Webex", #"https://[a-z0-9-]+\.webex\.com/[A-Za-z0-9%._~/?=&-]+"#),
    ]

    static func find(in texts: [String?]) -> Found? {
        for text in texts.compactMap({ $0 }) where !text.isEmpty {
            for p in patterns {
                guard let re = try? Regex(p.regex), let m = text.firstMatch(of: re) else { continue }
                return Found(url: String(text[m.range]), service: p.service)
            }
        }
        return nil
    }
}

/// Lịch trong app Lịch, nhóm theo tài khoản (iCloud, Google, Exchange…) cho phần chọn lịch trong Cài đặt.
struct CalendarSourceGroup: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        var id: String
        var title: String
        var color: Color
    }
    var id: String
    var title: String
    var items: [Item]
}

enum CalendarMonth {
    /// Ngày 1 của tháng chứa `d` (đầu ngày).
    static func first(of d: Date, calendar: Calendar) -> Date {
        let c = calendar.dateComponents([.year, .month], from: d)
        return calendar.date(from: c).map { calendar.startOfDay(for: $0) } ?? calendar.startOfDay(for: d)
    }

    /// 6 tuần (42 ngày) phủ tháng có ngày 1 là `first`, bắt đầu từ ngày đầu tuần theo vùng của máy
    /// (`firstWeekday`: thứ Hai ở Việt Nam, Chủ nhật ở Mỹ).
    static func grid(month first: Date, calendar: Calendar) -> [Date] {
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        guard let start = calendar.date(byAdding: .day, value: -lead, to: first) else { return [] }
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}

// MARK: - Module

/// Lời nhắc chưa xong, có hạn (app Lời nhắc).
struct CalendarReminder: Identifiable, Equatable {
    var id: String
    var title: String
    var due: Date
    var hasTime: Bool
    var overdue: Bool
    var color: Color
}

/// Dòng báo dưới ô Thêm nhanh: đã thêm, đã xong (kèm Hoàn tác), hay lỗi.
struct CalendarNote: Equatable {
    var text: String
    var ok: Bool
    /// Lời nhắc vừa đánh dấu xong: bấm Hoàn tác để bỏ dấu.
    var undoReminder: String?
}

struct CalendarEvent: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var color: Color
    var meeting: MeetingLink.Found?
}

@MainActor @Observable
final class CalendarModule: ZModule {
    static let id = "calendar"
    static var name: String { L("Lịch", "Calendar") }
    static let replaces = "Itsycal"
    static let symbol = "calendar"
    static var summary: String {
        L("Tuần này và sự kiện sắp tới ngay trong notch, bấm một lần là vào họp Meet, Zoom, Teams. Thêm nhanh sự kiện, lời nhắc bằng câu như \"gọi mẹ 6h chiều\". Không gửi đi đâu.",
          "This week and your next event right in the notch, one click to join Meet, Zoom or Teams. Quick-add events and reminders by typing \"call mum 6pm\". Nothing leaves your Mac.")
    }

    enum Access { case notAsked, granted, denied }
    enum QuickKind: String { case reminder, event }

    private(set) var access: Access = .notAsked
    /// Quyền Lời nhắc, riêng với quyền Lịch (chỉ hỏi khi thêm lời nhắc lần đầu).
    private(set) var remindersAccess: Access = .notAsked
    /// Lời nhắc của ngày đang chọn (hôm nay: cả việc quá hạn). Chỉ đọc khi tab Lịch hiện.
    private(set) var reminders: [CalendarReminder] = []
    /// Ô Thêm nhanh tạo lời nhắc hay sự kiện.
    var quickKind = QuickKind(rawValue: Pref.string("calendar.quickKind", "reminder")) ?? .reminder {
        didSet { Pref.set("calendar.quickKind", quickKind.rawValue) }
    }
    private(set) var note: CalendarNote?
    /// Hộp hỏi quyền của macOS đang mở (giữa màn hình): notch giữ mở tới khi có trả lời.
    private(set) var awaitingPermission = false
    /// Ngày 1 của tháng đang xem.
    private(set) var month = CalendarMonth.first(of: Date(), calendar: .current)
    private(set) var selected = Calendar.current.startOfDay(for: Date())
    /// 42 ô của lưới tháng.
    private(set) var days: [Date] = []
    private(set) var busyDays: Set<Date> = []
    private(set) var events: [CalendarEvent] = []
    /// Các lịch đang có, theo tài khoản (Cài đặt hiện để chọn).
    private(set) var sources: [CalendarSourceGroup] = []
    /// Lịch người dùng tắt (calendarIdentifier): không hiện sự kiện, không chấm ngày bận.
    private(set) var hiddenCalendars = Set(Pref.d.stringArray(forKey: "calendar.hidden") ?? [])

    @ObservationIgnored private var store: EKEventStore?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Số view lịch đang hiện (tab Lịch trên mọi màn): hai view có thể hiện / ẩn đan xen khi đổi màn / tab.
    @ObservationIgnored private var visibleCount = 0
    @ObservationIgnored private var tabCount = 0
    @ObservationIgnored private var stale = true
    @ObservationIgnored private var noteWork: DispatchWorkItem?
    @ObservationIgnored private var permissionTimeout: DispatchWorkItem?
    /// Lần đọc lời nhắc mới nhất (kết quả cũ về muộn thì bỏ).
    @ObservationIgnored private var reminderFetch = 0
    private var visible: Bool { visibleCount > 0 }
    #if DEBUG
    @ObservationIgnored fileprivate var previewing = false
    /// Chỉ `--render-ui`: chữ có sẵn trong ô Thêm nhanh.
    @ObservationIgnored var previewQuickText = ""
    #endif

    init() {}

    func start() {
        access = Self.currentAccess()
        remindersAccess = Self.currentRemindersAccess()
        if access == .granted || remindersAccess == .granted { store = EKEventStore() }
        refreshSources()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        })
        observers.append(nc.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.month = CalendarMonth.first(of: Date(), calendar: .current)
                self.selected = Calendar.current.startOfDay(for: Date())
                self.changed()
            }
        })
    }

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        noteWork?.cancel()
        permissionTimeout?.cancel()
        awaitingPermission = false
        ModuleManager.shared.module(NotchModule.self)?.calendarStopped()
        note = nil
        reminders = []
        store = nil
        events = []
        busyDays = []
        days = []
        sources = []
    }

    private static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    private static func currentRemindersAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    // MARK: Đọc

    /// Cột lịch / tab Lịch hiện ra (notch mở) / ẩn đi.
    func setVisible(_ on: Bool) {
        visibleCount = max(0, visibleCount + (on ? 1 : -1))
        if on && stale { reload() }
    }

    /// Tab Lịch hiện / ẩn: chỉ khi hiện mới đọc lời nhắc.
    func setTabVisible(_ on: Bool) {
        tabCount = max(0, tabCount + (on ? 1 : -1))
        if on { loadReminders() } else if tabCount == 0 { reminders = [] }
    }

    private func changed() {
        stale = true
        refreshSources()
        if visible { reload() }
    }

    /// Đọc lại danh sách lịch (thêm tài khoản Google, tạo / xoá lịch đều báo EKEventStoreChanged).
    private func refreshSources() {
        #if DEBUG
        if previewing { return }
        #endif
        guard access == .granted, let store else { sources = []; return }
        let groups = Dictionary(grouping: store.calendars(for: .event)) { $0.source?.sourceIdentifier ?? "" }
        let next = groups.map { id, cals in
            CalendarSourceGroup(id: id, title: cals.first?.source?.title ?? L("Khác", "Other"),
                                items: cals.map { .init(id: $0.calendarIdentifier, title: $0.title, color: Color(nsColor: $0.color)) }
                                    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if next != sources { sources = next }
    }

    func setShown(_ id: String, _ shown: Bool) {
        if shown { hiddenCalendars.remove(id) } else { hiddenCalendars.insert(id) }
        Pref.set("calendar.hidden", hiddenCalendars.sorted())
        changed()
    }

    /// Cài đặt hệ thống → Tài khoản internet (thêm Google, Exchange…).
    static func openInternetAccounts() {
        let ws = NSWorkspace.shared
        if let url = URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"), ws.open(url) { return }
        ws.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    func reload() {
        #if DEBUG
        if previewing { return }
        #endif
        stale = false
        loadReminders()
        let cal = Calendar.current
        days = CalendarMonth.grid(month: month, calendar: cal)
        guard access == .granted, let store, let first = days.first, let last = days.last,
              let end = cal.date(byAdding: .day, value: 1, to: last) else {
            busyDays = []
            events = []
            return
        }
        // Tắt hết lịch thì không có gì (predicate với mảng rỗng không chắc là "không lịch nào").
        let shown = store.calendars(for: .event).filter { !hiddenCalendars.contains($0.calendarIdentifier) }
        guard !shown.isEmpty else {
            busyDays = []
            events = []
            return
        }
        let all = store.events(matching: store.predicateForEvents(withStart: first, end: end, calendars: shown))
            .filter { !Self.declined($0) }
        var busy = Set<Date>()
        for e in all {
            var d = cal.startOfDay(for: e.startDate)
            // Sự kiện kéo dài nhiều ngày: chấm mọi ngày nó đi qua (endDate là mốc kết thúc, không tính).
            while d < e.endDate && d < end {
                busy.insert(d)
                guard let next = cal.date(byAdding: .day, value: 1, to: d) else { break }
                d = next
            }
        }
        busyDays = busy
        events = Self.agenda(all, day: selected, calendar: cal)
    }

    private static func declined(_ e: EKEvent) -> Bool {
        e.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
    }

    /// Sự kiện của ngày đang chọn. Hôm nay thì bỏ sự kiện đã xong. Sự kiện có giờ trước, cả ngày sau.
    private static func agenda(_ all: [EKEvent], day: Date, calendar cal: Calendar) -> [CalendarEvent] {
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: day) else { return [] }
        let now = Date()
        let isToday = cal.isDateInToday(day)
        return all
            .filter { $0.startDate < dayEnd && $0.endDate > day && (!isToday || $0.endDate > now) }
            .sorted { ($0.isAllDay ? 1 : 0, $0.startDate) < ($1.isAllDay ? 1 : 0, $1.startDate) }
            .map { e in
                CalendarEvent(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? L("Không tên", "Untitled"),
                              start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                              color: e.calendar.map { Color(nsColor: $0.color) } ?? ZTheme.blue.light,
                              meeting: MeetingLink.find(in: [e.url?.absoluteString, e.location, e.notes]))
            }
    }

    // MARK: Thao tác

    /// Chọn ngày; ngày của tháng bên cạnh (ô mờ) thì chuyển sang tháng đó.
    func select(_ day: Date) {
        let cal = Calendar.current
        selected = cal.startOfDay(for: day)
        month = CalendarMonth.first(of: day, calendar: cal)
        reload()
    }

    /// Tháng trước / sau: chọn hôm nay nếu nó nằm trong tháng đó, không thì ngày 1.
    func shiftMonth(_ by: Int) {
        let cal = Calendar.current
        guard let m = cal.date(byAdding: .month, value: by, to: month) else { return }
        month = m
        let today = cal.startOfDay(for: Date())
        selected = cal.isDate(today, equalTo: m, toGranularity: .month) ? today : m
        reload()
    }

    func goToday() { select(Date()) }

    var showsToday: Bool { Calendar.current.isDateInToday(selected) }

    func requestAccess() {
        if access == .denied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        beginAwaiting()
        EKEventStore().requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.access = granted ? .granted : .denied
                    if granted { self.store = EKEventStore() }
                    self.endAwaiting()
                    self.refreshSources()
                    self.reload()
                }
            }
        }
    }

    func requestRemindersAccess() {
        if remindersAccess == .denied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        beginAwaiting()
        EKEventStore().requestFullAccessToReminders { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.remindersAccess = granted ? .granted : .denied
                    // Store tạo trước khi có quyền không thấy lời nhắc: tạo lại.
                    if granted { self.store = EKEventStore() }
                    self.endAwaiting()
                    self.reload()
                }
            }
        }
    }

    /// Hộp hỏi quyền nằm giữa màn hình, chuột rời notch để bấm: giữ notch mở (tối đa 60 s) cho tới khi có trả lời.
    private func beginAwaiting() {
        awaitingPermission = true
        permissionTimeout?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.endAwaiting() } }
        permissionTimeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
    }

    private func endAwaiting() {
        guard awaitingPermission else { return }
        awaitingPermission = false
        permissionTimeout?.cancel()
        permissionTimeout = nil
        ModuleManager.shared.module(NotchModule.self)?.releaseHold(after: 5)
    }

    // MARK: Lời nhắc

    /// Lời nhắc chưa xong của ngày đang chọn; hôm nay thì cả việc quá hạn. EventKit trả về trên luồng nền.
    private func loadReminders() {
        #if DEBUG
        if previewing { return }
        #endif
        guard tabCount > 0, remindersAccess == .granted, let store else {
            if !reminders.isEmpty { reminders = [] }
            return
        }
        let cal = Calendar.current
        let day = selected
        guard let end = cal.date(byAdding: .day, value: 1, to: day) else { return }
        let isToday = cal.isDateInToday(day)
        reminderFetch += 1
        let fetch = reminderFetch
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: isToday ? nil : day, ending: end, calendars: nil)
        store.fetchReminders(matching: predicate) { items in
            let now = Date()
            let startOfToday = cal.startOfDay(for: now)
            let list: [CalendarReminder] = (items ?? []).compactMap { r in
                guard let comps = r.dueDateComponents, let due = cal.date(from: comps) else { return nil }
                let hasTime = comps.hour != nil
                return CalendarReminder(id: r.calendarItemIdentifier, title: r.title ?? "", due: due, hasTime: hasTime,
                                        overdue: hasTime ? due < now : due < startOfToday,
                                        color: r.calendar.map { Color(cgColor: $0.cgColor) } ?? ZTheme.orange.light)
            }
            .sorted { ($0.overdue ? 0 : 1, $0.hasTime ? 1 : 0, $0.due) < ($1.overdue ? 0 : 1, $1.hasTime ? 1 : 0, $1.due) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.reminderFetch == fetch, self.tabCount > 0 else { return }
                    if self.reminders != list { self.reminders = list }
                }
            }
        }
    }

    /// Đánh dấu xong (lời nhắc biến khỏi danh sách qua EKEventStoreChanged), kèm Hoàn tác.
    func complete(_ r: CalendarReminder) {
        guard setCompleted(r.id, true) else { return }
        show(CalendarNote(text: L("Đã xong “\(r.title)”", "Done: “\(r.title)”"), ok: true, undoReminder: r.id))
    }

    func undoComplete(_ id: String) {
        _ = setCompleted(id, false)
        show(nil)
    }

    private func setCompleted(_ id: String, _ done: Bool) -> Bool {
        guard let store, let item = store.calendarItem(withIdentifier: id) as? EKReminder else { return false }
        item.isCompleted = done
        do {
            try store.save(item, commit: true)
            return true
        } catch {
            show(CalendarNote(text: L("Không lưu được vào Lời nhắc", "Couldn't save to Reminders"), ok: false))
            return false
        }
    }

    // MARK: Thêm nhanh

    /// Đọc câu theo ngày giờ hiện tại của máy.
    static func parseQuick(_ text: String, now: Date = Date()) -> QuickAdd.Result {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        return QuickAdd.parse(text, today: QuickAdd.Day(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1),
                              now: QuickAdd.Time(hour: c.hour ?? 0, minute: c.minute ?? 0))
    }

    static func today() -> QuickAdd.Day {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return QuickAdd.Day(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1)
    }

    static func date(_ d: QuickAdd.Day, _ t: QuickAdd.Time? = nil) -> Date? {
        Calendar.current.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: t?.hour ?? 0, minute: t?.minute ?? 0))
    }

    /// Cần quyền nào trước khi thêm được (nil = đủ quyền).
    var quickAddNeedsAccess: Access? {
        let a = quickKind == .reminder ? remindersAccess : access
        return a == .granted ? nil : a
    }

    /// Thêm sự kiện / lời nhắc từ câu gõ. true = đã thêm (xoá ô nhập).
    @discardableResult
    func quickAdd(_ text: String) -> Bool {
        let r = Self.parseQuick(text)
        guard !r.title.isEmpty else {
            show(CalendarNote(text: L("Gõ việc cần làm trước đã", "Type what to add first"), ok: false))
            return false
        }
        if quickAddNeedsAccess != nil {
            quickKind == .reminder ? requestRemindersAccess() : requestAccess()
            return false
        }
        guard let store else { return false }
        do {
            switch quickKind {
            case .event:
                guard let calendar = store.defaultCalendarForNewEvents else {
                    show(CalendarNote(text: L("Chưa có lịch nào để thêm vào", "No calendar to add to"), ok: false))
                    return false
                }
                let e = EKEvent(eventStore: store)
                e.title = r.title
                e.calendar = calendar
                let day = r.day ?? Self.today()
                if let t = r.time, let start = Self.date(day, t) {
                    e.startDate = start
                    e.endDate = start.addingTimeInterval(3600)
                } else if let start = Self.date(day), let end = Calendar.current.date(byAdding: .day, value: 1, to: start) {
                    e.isAllDay = true
                    e.startDate = start
                    e.endDate = end
                }
                try store.save(e, span: .thisEvent, commit: true)
            case .reminder:
                guard let list = store.defaultCalendarForNewReminders() else {
                    show(CalendarNote(text: L("Chưa có danh sách Lời nhắc nào", "No Reminders list to add to"), ok: false))
                    return false
                }
                let rem = EKReminder(eventStore: store)
                rem.title = r.title
                rem.calendar = list
                if let d = r.day {
                    var comps = DateComponents(year: d.year, month: d.month, day: d.day)
                    if let t = r.time {
                        comps.hour = t.hour
                        comps.minute = t.minute
                        comps.timeZone = .current
                        // Có giờ thì báo đúng giờ, như app Lời nhắc.
                        if let at = Self.date(d, t) { rem.addAlarm(EKAlarm(absoluteDate: at)) }
                    }
                    rem.dueDateComponents = comps
                }
                try store.save(rem, commit: true)
            }
        } catch {
            show(CalendarNote(text: L("Không thêm được: \(error.localizedDescription)", "Couldn't add: \(error.localizedDescription)"), ok: false))
            return false
        }
        show(CalendarNote(text: L("Đã thêm “\(r.title)”", "Added “\(r.title)”") + " · " + Self.describe(r, kind: quickKind, withKind: false), ok: true))
        // Nhảy tới ngày của việc vừa thêm để thấy nó trong danh sách.
        if let d = r.day, let date = Self.date(d), Calendar.current.startOfDay(for: date) != selected {
            select(date)
        } else {
            reload()
        }
        return true
    }

    /// Hiện dòng báo vài giây (có Hoàn tác thì lâu hơn).
    private func show(_ n: CalendarNote?) {
        noteWork?.cancel()
        note = n
        guard n != nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.note = nil } }
        noteWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (n?.undoReminder != nil ? 6 : 4), execute: w)
    }

    /// "Lời nhắc · 18:00 hôm nay", "Sự kiện · cả ngày T7 20/12".
    static func describe(_ r: QuickAdd.Result, kind: QuickKind, withKind: Bool = true) -> String {
        let what = kind == .reminder ? L("Lời nhắc", "Reminder") : L("Sự kiện", "Event")
        let when: String
        if let d = r.day {
            let day = dayLabel(d)
            if let t = r.time {
                when = String(format: "%02d:%02d ", t.hour, t.minute) + day
            } else {
                when = (kind == .event ? L("cả ngày ", "all day ") : "") + day
            }
        } else {
            when = kind == .reminder ? L("không hẹn ngày", "no date") : L("cả ngày hôm nay", "all day today")
        }
        return withKind ? "\(what) · \(when)" : when
    }

    /// "hôm nay", "mai", "T4 17/12".
    static func dayLabel(_ d: QuickAdd.Day) -> String {
        let cal = Calendar.current
        guard let date = Self.date(d) else { return "" }
        if cal.isDateInToday(date) { return L("hôm nay", "today") }
        if cal.isDateInTomorrow(date) { return L("mai", "tomorrow") }
        if LangState.shared.isVietnamese { return "\(weekday(date)) \(d.day)/\(d.month)" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEE, MMM d"
        return f.string(from: date)
    }

    func openCalendarApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func join(_ m: MeetingLink.Found) {
        if let url = URL(string: m.url) { NSWorkspace.shared.open(url) }
    }

    // MARK: Chữ

    static func monthTitle(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .year], from: d)
        if LangState.shared.isVietnamese { return "Tháng \(c.month ?? 1), \(c.year ?? 2000)" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "LLLL yyyy"
        return f.string(from: d)
    }

    static func weekday(_ d: Date) -> String {
        let w = Calendar.current.component(.weekday, from: d)   // 1 = Chủ nhật
        let vi = ["CN", "T2", "T3", "T4", "T5", "T6", "T7"]
        let en = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return (LangState.shared.isVietnamese ? vi : en)[(w - 1) % 7]
    }

    static func timeRange(_ e: CalendarEvent) -> String {
        if e.allDay { return L("Cả ngày", "All day") }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "\(f.string(from: e.start)) – \(f.string(from: e.end))"
    }

    // MARK: Cài đặt

    func settingsView() -> AnyView {
        moduleForm {
            Section {
                LabeledContent(L("Quyền đọc Lịch", "Calendar access")) {
                    switch access {
                    case .granted: Text(L("Đã cho phép", "Allowed")).foregroundStyle(.green)
                    case .denied:
                        Button(L("Mở Cài đặt hệ thống", "Open System Settings")) { self.requestAccess() }
                    case .notAsked:
                        Button(L("Cho phép", "Allow")) { self.requestAccess() }
                    }
                }
                LabeledContent(L("Quyền Lời nhắc", "Reminders access")) {
                    switch remindersAccess {
                    case .granted: Text(L("Đã cho phép", "Allowed")).foregroundStyle(.green)
                    case .denied:
                        Button(L("Mở Cài đặt hệ thống", "Open System Settings")) { self.requestRemindersAccess() }
                    case .notAsked:
                        Button(L("Cho phép", "Allow")) { self.requestRemindersAccess() }
                    }
                }
                Text(L("Lịch hiện ở tab Lịch của notch: cả tháng, việc trong ngày gồm sự kiện và lời nhắc. zMac đọc từ app Lịch và Lời nhắc của macOS (mọi tài khoản bạn đã thêm: iCloud, Google, Exchange), chỉ ghi khi bạn thêm bằng ô Thêm nhanh hay đánh dấu xong một lời nhắc, không gửi đi đâu. Link Meet, Zoom, Teams, Webex trong sự kiện thành nút vào họp.",
                       "The calendar lives in the notch's Calendar tab: the whole month plus the day's events and reminders. zMac reads from the macOS Calendar and Reminders apps (every account you added: iCloud, Google, Exchange). It only writes when you add something with Quick add or mark a reminder done, and never sends anything. Meet, Zoom, Teams and Webex links become a join button."))
                    .font(.caption).foregroundStyle(.secondary)
                Text(L("Thêm nhanh hiểu: \"gọi mẹ 6h chiều\", \"họp 15:30 mai\", \"nộp báo cáo 20/12\", \"uống thuốc tối nay\", \"họp thứ 5 tuần sau\", \"call mum 6pm tomorrow\". Lời nhắc có giờ thì báo đúng giờ.",
                       "Quick add understands \"call mum 6pm\", \"meeting tomorrow 3:30pm\", \"report 20/12\", \"gym friday 7am\" and Vietnamese like \"họp 15:30 mai\". Timed reminders alert you at that time."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if access == .granted {
                ForEach(sources) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            Toggle(isOn: Binding(get: { !self.hiddenCalendars.contains(item.id) },
                                                 set: { self.setShown(item.id, $0) })) {
                                HStack(spacing: 8) {
                                    Circle().fill(item.color).frame(width: 9, height: 9)
                                    Text(item.title)
                                }
                            }
                        }
                    }
                }
            }
            Section(L("Google Calendar", "Google Calendar")) {
                HStack {
                    Button(L("Thêm tài khoản Google…", "Add a Google account…")) { Self.openInternetAccounts() }
                    Spacer()
                }
                Text(L("Trong Tài khoản internet chọn Google, đăng nhập rồi bật Lịch. macOS tự đồng bộ và zMac thấy lịch Google ngay, không cần đăng nhập riêng trong zMac hay để zMac gọi mạng. Muốn sự kiện mới hiện nhanh hơn: app Lịch → Cài đặt → Tài khoản → Làm mới lịch.",
                       "In Internet Accounts pick Google, sign in and turn on Calendars. macOS keeps it in sync and zMac sees your Google calendars right away, with no separate sign-in in zMac and no network calls from zMac. For new events to show up sooner: Calendar app → Settings → Accounts → Refresh Calendars."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Giao diện (tab Lịch của notch)

/// Tháng đang xem (bấm để về hôm nay), tháng trước / sau.
struct CalendarMonthHeader: View {
    let cal: CalendarModule

    var body: some View {
        HStack(spacing: 4) {
            Button { cal.goToday() } label: {
                Text(CalendarModule.monthTitle(cal.month))
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Về hôm nay", "Back to today"))
            Spacer(minLength: 4)
            if !cal.showsToday {
                Button(L("Hôm nay", "Today")) { cal.goToday() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.trailing, 4)
            }
            button("chevron.left", L("Tháng trước", "Previous month")) { cal.shiftMonth(-1) }
            button("chevron.right", L("Tháng sau", "Next month")) { cal.shiftMonth(1) }
        }
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Lưới cả tháng (6 tuần): hôm nay nền đỏ, ngày đang chọn nền mờ, chấm ngày có sự kiện, ngày của tháng bên cạnh mờ đi.
struct CalendarMonthGrid: View {
    let cal: CalendarModule

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(cal.days.prefix(7), id: \.self) { d in
                    Text(CalendarModule.weekday(d))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 2)
            ForEach(0..<(cal.days.count / 7), id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(cal.days[(row * 7)..<(row * 7 + 7)], id: \.self) { d in
                        cell(d, today: today, inMonth: calendar.isDate(d, equalTo: cal.month, toGranularity: .month))
                    }
                }
            }
        }
    }

    private func cell(_ d: Date, today: Date, inMonth: Bool) -> some View {
        let isToday = d == today
        let isSelected = d == cal.selected
        return VStack(spacing: 1) {
            Text("\(Calendar.current.component(.day, from: d))")
                .font(.system(size: 11.5, weight: isToday || isSelected ? .bold : .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(isToday || isSelected ? 1 : inMonth ? 0.85 : 0.3))
                .frame(width: 22, height: 18)
                .background {
                    if isToday {
                        Circle().fill(Color(hex: 0xFF453A)).frame(width: 19, height: 19)
                    } else if isSelected {
                        Circle().fill(.white.opacity(0.16)).frame(width: 19, height: 19)
                    }
                }
            Circle()
                .fill(.white.opacity(cal.busyDays.contains(d) ? (inMonth ? 0.55 : 0.25) : 0))
                .frame(width: 3, height: 3)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { cal.select(d) }
    }
}

struct CalendarJoinButton: View {
    let cal: CalendarModule
    let meeting: MeetingLink.Found
    /// Trong danh sách của tab Lịch: thấp hơn để vừa một dòng.
    var compact = false

    var body: some View {
        Button { cal.join(meeting) } label: {
            Label(meeting.service, systemImage: "video.fill")
                .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 7 : 9)
                .padding(.vertical, compact ? 2 : 5)
                .background(Capsule().fill(Color(hex: 0x2F7BF6)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(meeting.url)
    }
}

/// Chưa có quyền Lịch: lời mời cho phép (hoặc mở Cài đặt nếu đã từ chối).
struct CalendarPermissionPrompt: View {
    let cal: CalendarModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(cal.access == .denied
                 ? L("zMac chưa được đọc Lịch. Bật trong Cài đặt hệ thống → Quyền riêng tư → Lịch.",
                     "zMac can't read your calendar yet. Turn it on in System Settings → Privacy → Calendars.")
                 : L("Xem tuần này và cuộc họp sắp tới ngay tại đây. Không gửi đi đâu.",
                     "See this week and your next meeting right here. Nothing leaves your Mac."))
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            Button { cal.requestAccess() } label: {
                Text(cal.access == .denied ? L("Mở Cài đặt", "Open Settings") : L("Cho phép đọc Lịch", "Allow Calendar"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.white))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

#if DEBUG
extension CalendarModule {
    /// Chỉ cho `--render-ui`: dòng báo dưới ô Thêm nhanh.
    func previewNote(_ n: CalendarNote?) { note = n }

    /// Chỉ cho `--render-ui`: tuần mẫu, không đụng EventKit.
    func previewSample() {
        previewing = true
        access = .granted
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        month = CalendarMonth.first(of: today, calendar: cal)
        days = CalendarMonth.grid(month: month, calendar: cal)
        selected = today
        busyDays = Set([3, 8, 9, 15, 17, 22, 24, 29].compactMap { cal.date(byAdding: .day, value: $0 - 1, to: month) })
        sources = [
            CalendarSourceGroup(id: "g", title: "ban@gmail.com", items: [
                .init(id: "g1", title: "ban@gmail.com", color: ZTheme.green.light),
                .init(id: "g2", title: "Ngày lễ ở Việt Nam", color: ZTheme.blue.light),
            ]),
            CalendarSourceGroup(id: "i", title: "iCloud", items: [
                .init(id: "i1", title: "Cá nhân", color: ZTheme.orange.light),
                .init(id: "i2", title: "Công việc", color: ZTheme.purple.light),
            ]),
        ]
        hiddenCalendars = ["g2"]
        let start = cal.date(bySettingHour: 17, minute: 0, second: 0, of: today) ?? today
        remindersAccess = .granted
        let morning = cal.date(bySettingHour: 9, minute: 0, second: 0, of: today) ?? today
        reminders = [
            CalendarReminder(id: "r0", title: "Gửi hợp đồng cho anh Nam", due: cal.date(byAdding: .day, value: -1, to: today) ?? today,
                             hasTime: false, overdue: true, color: ZTheme.orange.light),
            CalendarReminder(id: "r1", title: "Uống thuốc", due: morning.addingTimeInterval(3600 * 12), hasTime: true, overdue: false,
                             color: ZTheme.purple.light),
            CalendarReminder(id: "r2", title: "Gọi mẹ", due: morning.addingTimeInterval(3600 * 11), hasTime: true, overdue: false,
                             color: ZTheme.orange.light),
        ]
        events = [
            CalendarEvent(id: "1", title: "Demo sprint", start: start, end: start.addingTimeInterval(3600), allDay: false,
                          color: ZTheme.green.light,
                          meeting: MeetingLink.Found(url: "https://meet.google.com/abc-defg-hij", service: "Meet")),
            CalendarEvent(id: "2", title: "Gửi thiết kế", start: start.addingTimeInterval(5400),
                          end: start.addingTimeInterval(7200), allDay: false, color: ZTheme.orange.light, meeting: nil),
        ]
    }
}
#endif
