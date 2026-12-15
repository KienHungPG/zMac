import SwiftUI

// Tab Lịch trên notch: bên trái việc của ngày đang chọn (sự kiện và lời nhắc; bấm vòng tròn là xong, có Hoàn tác) và ô
// Thêm nhanh ("gọi mẹ 6h chiều", "họp 15:30 mai", vừa gõ vừa hiện sẽ thêm gì); bên phải lưới cả tháng. Panel chỉ nhận
// bàn phím khi bấm vào ô, Esc trả bàn phím cho app đang dùng.

struct NotchCalendarTab: View {
    let model: NotchSurface
    let cal: CalendarModule
    @State private var text: String
    @FocusState private var focused: Bool

    init(model: NotchSurface, cal: CalendarModule) {
        self.model = model
        self.cal = cal
        #if DEBUG
        _text = State(initialValue: cal.previewQuickText)
        #else
        _text = State(initialValue: "")
        #endif
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                agenda.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                quickAdd
                status.frame(height: 14)
            }
            Rectangle().fill(.white.opacity(0.1)).frame(width: 1).padding(.horizontal, 18)
            VStack(alignment: .leading, spacing: 6) {
                CalendarMonthHeader(cal: cal)
                if cal.access == .granted {
                    CalendarMonthGrid(cal: cal)
                } else {
                    CalendarPermissionPrompt(cal: cal)
                }
            }
            .frame(width: 252)
        }
        .onAppear {
            cal.setVisible(true)
            cal.setTabVisible(true)
        }
        .onDisappear {
            cal.setVisible(false)
            cal.setTabVisible(false)
            if focused { model.releaseKey() }
        }
    }

    // MARK: Việc trong ngày

    private enum Item: Identifiable {
        case event(CalendarEvent)
        case reminder(CalendarReminder)

        var id: String {
            switch self {
            case .event(let e): "e" + e.id
            case .reminder(let r): "r" + r.id
            }
        }

        /// Lời nhắc quá hạn trước, rồi việc cả ngày / không giờ, rồi theo giờ.
        var order: (Int, Date) {
            switch self {
            case .event(let e): (e.allDay ? 1 : 2, e.start)
            case .reminder(let r): (r.overdue ? 0 : r.hasTime ? 2 : 1, r.due)
            }
        }
    }

    private var items: [Item] {
        (cal.events.map(Item.event) + cal.reminders.map(Item.reminder)).sorted { $0.order < $1.order }
    }

    /// "Hôm nay, T4 16/12" / "Today, Wed, Dec 16"; ngày khác chỉ có thứ và ngày.
    private var dayTitle: String {
        let d = cal.selected
        let short: String
        if LangState.shared.isVietnamese {
            let c = Calendar.current.dateComponents([.month, .day], from: d)
            short = "\(CalendarModule.weekday(d)) \(c.day ?? 1)/\(c.month ?? 1)"
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = "EEE, MMM d"
            short = f.string(from: d)
        }
        return Calendar.current.isDateInToday(d) ? L("Hôm nay", "Today") + ", " + short : short
    }

    private var agenda: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(dayTitle).font(.system(size: 12.5, weight: .bold))
            if cal.access != .granted && cal.remindersAccess != .granted {
                CalendarPermissionPrompt(cal: cal)
            } else if items.isEmpty {
                Text(Calendar.current.isDateInToday(cal.selected) ? L("Hôm nay không còn việc gì", "Nothing left today")
                                                                    : L("Không có việc gì", "Nothing planned"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { row($0) }
                    }
                    .padding(.bottom, 6)
                }
                // Còn việc ở dưới: mờ dần mép dưới thay vì cắt ngang chữ.
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            }
        }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        switch item {
        case .event(let e):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5).fill(e.color).frame(width: 3, height: 14).frame(width: 14)
                timeLabel(e.allDay ? L("Cả ngày", "All day") : Self.hhmm(e.start), color: .white.opacity(0.55))
                Text(e.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if let m = e.meeting { CalendarJoinButton(cal: cal, meeting: m, compact: true) }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .onTapGesture { cal.openCalendarApp() }
            .help(CalendarModule.timeRange(e))
        case .reminder(let r):
            HStack(spacing: 8) {
                Button { cal.complete(r) } label: {
                    Circle().strokeBorder(r.color, lineWidth: 1.6)
                        .frame(width: 13, height: 13)
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Đánh dấu xong", "Mark as done"))
                timeLabel(Self.reminderTime(r), color: r.overdue ? Color(hex: 0xFF6B60) : .white.opacity(0.55))
                Text(r.title).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 20)
        }
    }

    private func timeLabel(_ s: String, color: Color) -> some View {
        Text(s)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(width: 46, alignment: .leading)
    }

    private static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// Quá hạn từ hôm trước: ngày ("15/12"); có giờ: giờ; còn lại để trống.
    private static func reminderTime(_ r: CalendarReminder) -> String {
        let cal = Calendar.current
        if r.due < cal.startOfDay(for: Date()) {
            let c = cal.dateComponents([.day, .month], from: r.due)
            return "\(c.day ?? 1)/\(c.month ?? 1)"
        }
        return r.hasTime ? hhmm(r.due) : ""
    }

    // MARK: Thêm nhanh

    private var quickAdd: some View {
        HStack(spacing: 8) {
            kindPicker
            TextField(L("Thêm nhanh: gọi mẹ 6h chiều, họp 15:30 mai…", "Quick add: call mum 6pm, lunch friday…"),
                      text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.escape) {
                    text = ""
                    focused = false
                    model.releaseKey()
                    return .handled
                }
            trailing
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(focused ? 0.12 : 0.08)))
    }

    private var kindPicker: some View {
        HStack(spacing: 2) {
            kindButton(.reminder, symbol: "bell.fill", help: L("Thêm vào Lời nhắc", "Add to Reminders"))
            kindButton(.event, symbol: "calendar", help: L("Thêm vào Lịch", "Add to Calendar"))
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.08)))
    }

    private func kindButton(_ k: CalendarModule.QuickKind, symbol: String, help: String) -> some View {
        let on = cal.quickKind == k
        return Button { cal.quickKind = k } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(on ? Color.black.opacity(0.85) : .white.opacity(0.6))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(on ? ZTheme.blue.light : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var typing: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Dưới ô nhập: đang gõ thì sẽ thêm gì; không gõ thì dòng báo vừa thêm / vừa xong (kèm Hoàn tác).
    @ViewBuilder private var status: some View {
        if typing {
            Text(CalendarModule.describe(CalendarModule.parseQuick(text), kind: cal.quickKind))
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .padding(.leading, 8)
        } else if let n = cal.note {
            HStack(spacing: 8) {
                Text(n.text)
                    .foregroundStyle(n.ok ? ZTheme.green.light : Color(hex: 0xFF8A80))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let id = n.undoReminder {
                    Button(L("Hoàn tác", "Undo")) { cal.undoComplete(id) }
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                        .foregroundStyle(ZTheme.blue.light)
                }
            }
            .font(.system(size: 11))
            .padding(.leading, 8)
        }
    }

    /// Trong ô: nút Enter, hoặc nút cho phép nếu chưa có quyền.
    @ViewBuilder private var trailing: some View {
        if typing {
            if let need = cal.quickAddNeedsAccess {
                pill(need == .denied ? L("Mở Cài đặt", "Open Settings")
                                     : cal.quickKind == .reminder ? L("Cho phép Lời nhắc", "Allow Reminders") : L("Cho phép Lịch", "Allow Calendar")) {
                    cal.quickKind == .reminder ? cal.requestRemindersAccess() : cal.requestAccess()
                }
            } else {
                Button(action: submit) {
                    Image(systemName: "return")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(width: 24, height: 20)
                        .background(Capsule().fill(ZTheme.blue.light))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(L("Thêm (Enter)", "Add (Return)"))
            }
        }
    }

    private func pill(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(ZTheme.blue.light))
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
    }

    private func submit() {
        if cal.quickAdd(text) { text = "" }
    }
}
