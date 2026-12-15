import AppKit
import SwiftUI

// Giao diện TeamLink: khung chat trên notch (chỉ tồn tại khi notch mở ở tab TeamLink), trang Cài đặt, bảng menu bar.

/// Số tin chưa đọc.
struct TeamBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 8.5, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: 14, minHeight: 14)
            .background(Capsule().fill(Color(hex: 0xFF5F57)))
    }
}

/// Chấm trạng thái kết nối.
struct TeamStateDot: View {
    let state: TeamModule.State

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
    }

    private var color: Color {
        switch state {
        case .online: ZTheme.green.light
        case .connecting, .waiting: Color(hex: 0xFFD60A)
        case .offline, .stopped: Color(hex: 0xFF5F57)
        case .idle: .white.opacity(0.3)
        }
    }
}

// MARK: - Notch

struct NotchTeamView: View {
    let team: TeamModule
    let notch: NotchSurface

    var body: some View {
        if team.hasTeam {
            HStack(spacing: 0) {
                sidebar.frame(width: 150)
                Rectangle().fill(.white.opacity(0.1)).frame(width: 1).padding(.vertical, 2).padding(.horizontal, 12)
                VStack(spacing: 6) {
                    if team.state != .online { banner }
                    TeamMessageList(team: team)
                    quickReplies
                    input
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "person.2.wave.2.fill").font(.system(size: 22)).foregroundStyle(ZTheme.blue.light)
                Text(L("Chưa vào team nào. Tạo team hoặc dán mã mời trong Cài đặt → TeamLink.",
                       "Not in a team yet. Create one or paste an invite in Settings → TeamLink."))
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                Button(L("Mở Cài đặt", "Open Settings")) {
                    notch.setOpen(false)
                    SettingsWindowController.shared.show(TeamModule.id)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(.white.opacity(0.14)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Cột người

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TeamStateDot(state: team.state)
                Text(team.config.team).lineLimit(1)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.55))
            .padding(.leading, 6)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    row(nil, title: L("Cả team", "Everyone"))
                    ForEach(team.others) { m in row(m.device, title: m.name) }
                }
            }
        }
    }

    private func row(_ peer: String?, title: String) -> some View {
        let selected = team.target == peer
        let unread = team.unread[TeamModule.key(peer)] ?? 0
        return Button {
            team.target = peer
        } label: {
            HStack(spacing: 7) {
                avatar(peer, title: title)
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if unread > 0 { TeamBadge(count: unread) }
            }
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .foregroundStyle(.white.opacity(selected ? 1 : 0.75))
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(selected ? 0.13 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func avatar(_ peer: String?, title: String) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Circle().fill(.white.opacity(peer == nil ? 0.14 : 0.9)).frame(width: 20, height: 20)
                .overlay {
                    if peer == nil {
                        Image(systemName: "person.2.fill").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
                    } else {
                        Text(String(title.prefix(1)).uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                    }
                }
            if let peer, team.online.contains(peer) {
                Circle().fill(ZTheme.green.light).frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
                    .offset(x: 1, y: 1)
            }
        }
    }

    // MARK: Trạng thái

    private var banner: some View {
        HStack(spacing: 7) {
            TeamStateDot(state: team.state)
            Text(team.statusText).lineLimit(1)
            if team.state == .waiting {
                Text(L("Vân tay ", "Fingerprint ") + team.fingerprint)
                    .font(.system(size: 11, weight: .semibold).monospaced())
                    .foregroundStyle(Color(hex: 0xFFD60A))
            }
            Spacer(minLength: 0)
            switch team.state {
            case .offline, .stopped:
                Button(L("Nối lại", "Reconnect")) { team.reconnect() }.buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(ZTheme.blue.light)
            default: EmptyView()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.07)))
    }

    // MARK: Trả lời nhanh lời gõ cửa

    @ViewBuilder private var quickReplies: some View {
        if let peer = team.target, let last = team.conversation(peer).last, last.knock, !last.mine, !last.answered,
           team.state == .online {
            HStack(spacing: 6) {
                ForEach(TeamModule.quickReplies, id: \.self) { text in
                    Button(text) { team.quickReply(text, to: last) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(.white.opacity(0.13)))
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Ô nhập

    private var input: some View {
        let canSend = team.canSend
        let draft = Binding(get: { team.draft }, set: { team.draft = $0 })
        let placeholder = team.target.map { L("Gửi riêng cho \(team.name(of: $0))…", "Message \(team.name(of: $0)) privately…") }
            ?? L("Nhắn cả team…", "Message everyone…")
        return HStack(spacing: 8) {
            Button { team.chooseFile() } label: { Image(systemName: "paperclip") }
                .buttonStyle(.plain)
                .disabled(!team.canSendFile)
                .help(L("Gửi file (tối đa 90 MB)", "Send a file (up to 90 MB)"))
            TextField(placeholder, text: draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onSubmit { team.sendDraft() }
                .onKeyPress(.escape) {
                    notch.dismissTeamKeyboard()
                    return .handled
                }
            if team.target != nil {
                Button { team.knock() } label: { Image(systemName: "hand.wave.fill").foregroundStyle(Color(hex: 0xFFD60A)) }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help(L("Gõ cửa: thẻ vàng nổi lên trên notch của người này", "Knock: a yellow card pops up on their notch"))
            }
            Button { team.sendDraft() } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 17))
            }
            .buttonStyle(.plain)
            .disabled(!canSend || team.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white.opacity(canSend ? 0.85 : 0.35))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.09)))
    }
}

/// Danh sách tin của cuộc trò chuyện đang chọn, cuộn xuống tin mới nhất.
struct TeamMessageList: View {
    let team: TeamModule

    var body: some View {
        let list = team.conversation(team.target)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(list) { m in TeamMessageRow(team: team, message: m).id(m.id) }
                }
                .padding(.vertical, 2)
            }
            .overlay {
                if list.isEmpty {
                    Text(team.target == nil ? L("Chưa có tin nào trong team.", "No messages in the team yet.")
                                            : L("Chưa nhắn gì với người này.", "No messages with this person yet."))
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.4))
                }
            }
            .onAppear { if let last = list.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: list.last?.id) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TeamMessageRow: View {
    let team: TeamModule
    let message: TeamMessage

    var body: some View {
        let m = message
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if m.knock { Image(systemName: "hand.wave.fill").foregroundStyle(Color(hex: 0xFFD60A)) }
                Text(m.mine ? L("Bạn", "You") : m.fromName)
                    .foregroundStyle(m.mine ? .white.opacity(0.55) : ZTheme.blue.light)
                Text(m.date.formatted(date: Calendar.current.isDateInToday(m.date) ? .omitted : .numeric, time: .shortened))
                    .foregroundStyle(.white.opacity(0.35))
                if let s = status { Text(s).foregroundStyle(.white.opacity(0.35)) }
                if m.shared { Text(L("admin chia sẻ", "shared by admin")).foregroundStyle(.white.opacity(0.35)) }
            }
            .font(.system(size: 10, weight: .semibold))
            if let f = m.file {
                file(f)
            } else {
                Text(m.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.92))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Mình gửi: đang gửi / đã tới / chờ người offline.
    private var status: String? {
        let m = message
        guard m.mine, m.file?.state != .uploading else { return nil }
        guard let delivered = m.delivered else { return L("đang gửi", "sending") }
        if let peer = m.peer {
            if delivered.contains(peer) { return L("đã tới", "delivered") }
            if m.queued.contains(peer) { return L("chờ online", "waiting to be online") }
            return nil
        }
        var parts: [String] = []
        if !delivered.isEmpty { parts.append(L("đã tới \(delivered.count)", "delivered to \(delivered.count)")) }
        if !m.queued.isEmpty { parts.append(L("\(m.queued.count) chờ online", "\(m.queued.count) offline")) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func file(_ f: TeamFileInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.fill").foregroundStyle(ZTheme.blue.light)
            VStack(alignment: .leading, spacing: 1) {
                Text(f.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(fileStatus(f)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            }
            if f.path != nil, f.state == .saved || f.state == .sent {
                Button(L("Hiện trong Finder", "Show in Finder")) { team.reveal(message) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ZTheme.blue.light)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
    }

    private func fileStatus(_ f: TeamFileInfo) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)
        switch f.state {
        case .uploading: return size + " · " + L("đang tải lên…", "uploading…")
        case .sent: return size + " · " + L("đã gửi", "sent")
        case .downloading: return size + " · " + L("đang tải về…", "downloading…")
        case .saved: return size + " · " + L("đã lưu vào Downloads", "saved to Downloads")
        case .failed(let why): return why
        }
    }
}

// MARK: - Bảng menu bar

struct TeamQuickView: View {
    let team: TeamModule

    var body: some View {
        HStack(spacing: 8) {
            TeamStateDot(state: team.state)
            VStack(alignment: .leading, spacing: 1) {
                Text(team.config.team).font(.system(size: 12, weight: .semibold))
                Text(summary).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
            if team.totalUnread > 0 { TeamBadge(count: team.totalUnread) }
            Button(L("Mở chat", "Open chat")) { team.open(team.target) }
                .disabled(ModuleManager.shared.module(NotchModule.self) == nil)
        }
    }

    private var summary: String {
        guard team.state == .online else { return team.statusText }
        let n = team.others.filter { team.online.contains($0.device) }.count
        return L("\(n) người khác đang online", "\(n) others online")
    }
}

// MARK: - Cài đặt

struct TeamSettingsView: View {
    let team: TeamModule
    @State private var name = ""
    @State private var code = ""
    @State private var server = ""
    @State private var teamID = ""
    @State private var error: String?
    @State private var confirmLeave = false
    @State private var removing: TeamMember?

    static let serverSource = "https://github.com/letoan1/notch-app/tree/main/server/team-link"

    var body: some View {
        Group {
            if team.hasTeam { joined } else { setup }
            privacy
            if ModuleManager.shared.module(NotchModule.self) == nil {
                Section {
                    Label(L("Cần bật Notch (máy không có notch thì bật cả notch giả) để chat và nhận thẻ báo tin.",
                            "Turn on Notch (and the virtual notch on Macs without one) to chat and get message cards."),
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(ZTheme.orange.light)
                }
            }
        }
        .onAppear {
            team.loadIdentityInBackground()
            if name.isEmpty { name = team.config.name.isEmpty ? (Host.current().localizedName ?? "Mac") : team.config.name }
        }
    }

    // MARK: Chưa có team

    @ViewBuilder private var setup: some View {
        Section(L("Máy này", "This Mac")) {
            TextField(L("Tên hiển thị", "Display name"), text: $name)
            if !team.fingerprint.isEmpty {
                LabeledContent(L("Vân tay", "Fingerprint")) {
                    Text(team.fingerprint).font(.body.monospaced()).textSelection(.enabled)
                }
            }
            Text(L("Tên và khoá công khai của máy này được gửi tới server khi tạo hay vào team. Lúc admin duyệt, đọc vân tay cho admin đối chiếu.",
                   "This Mac's name and public keys go to the server when you create or join a team. When the admin reviews you, read them the fingerprint."))
                .font(.caption).foregroundStyle(.secondary)
            if let notice = team.notice {
                Label(notice, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(ZTheme.orange.light)
            }
        }
        Section(L("Vào team bằng mã mời", "Join with an invite")) {
            TextField(L("Mã mời", "Invite code"), text: $code, prompt: Text(L("Dán mã admin gửi", "Paste the code from your admin")))
            HStack {
                Button(L("Vào team", "Join")) { error = team.join(code: code, name: name) }
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
            }
            Text(L("Dán mã admin gửi cho bạn. Mã dùng được trong 24 giờ; vào xong phải chờ admin duyệt.",
                   "Paste the code the admin sent you. It works for 24 hours; after joining, wait for the admin to approve you."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(L("Tạo team mới", "Create a team")) {
            TextField(L("Server", "Server"), text: $server, prompt: Text("wss://team-link.<tên>.workers.dev"))
            TextField(L("Mã team", "Team ID"), text: $teamID, prompt: Text("my-team"))
            HStack {
                Button(L("Tạo team", "Create")) { error = team.createTeam(server: server, team: teamID, name: name) }
                    .disabled(server.isEmpty || teamID.isEmpty)
                Spacer()
                if let url = URL(string: Self.serverSource) { Link(L("Mã nguồn server", "Server source"), destination: url) }
            }
            Text(L("Máy này thành admin: mời, duyệt và gỡ người khác. Dựng server một lần trên Cloudflare (gói miễn phí đủ cho team nhỏ): làm theo hướng dẫn trong mã nguồn server, rồi nhập địa chỉ wss:// nó in ra.",
                   "This Mac becomes the admin: it invites, approves and removes people. Set up the server once on Cloudflare (the free plan is enough for a small team): follow the guide in the server source, then enter the wss:// address it prints."))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let error {
            Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(ZTheme.orange.light) }
        }
    }

    // MARK: Đã có team

    @ViewBuilder private var joined: some View {
        Section {
            LabeledContent(L("Trạng thái", "Status")) {
                HStack(spacing: 6) { TeamStateDot(state: team.state); Text(team.statusText) }
            }
            LabeledContent("Team", value: team.config.team)
            LabeledContent("Server", value: team.config.server)
            LabeledContent(L("Máy này", "This Mac"), value: team.displayName + (team.isAdmin ? " · admin" : ""))
            LabeledContent(L("Vân tay", "Fingerprint")) {
                Text(team.fingerprint).font(.body.monospaced()).textSelection(.enabled)
            }
            if team.state == .waiting {
                Text(L("Đọc vân tay trên cho admin. Admin duyệt xong là bạn vào team, không cần làm gì thêm.",
                       "Read the fingerprint above to the admin. Once they approve, you're in; nothing else to do."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let notice = team.notice {
                Label(notice, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(ZTheme.orange.light)
            }
            HStack {
                Button(L("Mở chat trên notch", "Open chat on the notch")) { team.open(nil) }
                    .disabled(ModuleManager.shared.module(NotchModule.self) == nil)
                switch team.state {
                case .offline, .stopped: Button(L("Nối lại", "Reconnect")) { team.reconnect() }
                default: EmptyView()
                }
                Spacer()
                Button(L("Rời team", "Leave team"), role: .destructive) { confirmLeave = true }
            }
        }
        .confirmationDialog(L("Rời team trên máy này?", "Leave the team on this Mac?"), isPresented: $confirmLeave) {
            Button(L("Rời team", "Leave team"), role: .destructive) { team.leaveTeam() }
        } message: {
            Text(team.isAdmin
                 ? L("Máy này là admin. Rời rồi thì không ai mời, duyệt hay gỡ được nữa; muốn vậy phải tạo team mới. Lịch sử chat trên máy này bị xoá.",
                     "This Mac is the admin. Once it leaves, nobody can invite, approve or remove people; that needs a new team. Chat history on this Mac is deleted.")
                 : L("Lịch sử chat trên máy này bị xoá. Muốn vào lại thì xin admin mã mời mới.",
                     "Chat history on this Mac is deleted. To come back, ask the admin for a new invite."))
        }
        if team.isAdmin { admin }
        Section(L("Thành viên", "Members")) {
            if team.members.isEmpty {
                Text(L("Chưa có danh sách (đang nối).", "No list yet (connecting).")).foregroundStyle(.secondary)
            }
            ForEach(team.members) { m in
                HStack(spacing: 8) {
                    Circle().fill(team.online.contains(m.device) || m.device == team.device ? ZTheme.green.light : .secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Text(m.name)
                    if m.device == team.config.root { Text("admin").font(.caption).foregroundStyle(.secondary) }
                    if m.device == team.device { Text(L("máy này", "this Mac")).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Text(TeamCrypto.fingerprint(m.device)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    if team.isAdmin, m.device != team.device {
                        Button(L("Gỡ", "Remove")) { removing = m }.disabled(team.state != .online)
                    }
                }
            }
        }
        .confirmationDialog(L("Gỡ \(removing?.name ?? "") khỏi team?", "Remove \(removing?.name ?? "") from the team?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L("Gỡ", "Remove"), role: .destructive) {
                if let m = removing { team.remove(m) }
                removing = nil
            }
        }
    }

    @ViewBuilder private var admin: some View {
        Section(L("Mời người vào", "Invite people")) {
            HStack {
                Button(L("Tạo mã mời", "Create invite")) { team.makeInvite() }.disabled(team.state != .online)
                Spacer()
            }
            if let invite = team.lastInvite {
                HStack(alignment: .top) {
                    Text(invite).font(.caption.monospaced()).textSelection(.enabled).lineLimit(3)
                    Spacer()
                    Button(L("Chép", "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(invite, forType: .string)
                    }
                }
            }
            Text(L("Một mã dùng được cho nhiều người trong 24 giờ. Người vào phải được bạn duyệt: đối chiếu vân tay họ đọc với vân tay hiện ở đây.",
                   "One code works for several people for 24 hours. Everyone who joins needs your approval: compare the fingerprint they read out with the one shown here."))
                .font(.caption).foregroundStyle(.secondary)
        }
        if !team.joinRequests.isEmpty {
            Section(L("Chờ duyệt", "Waiting for approval")) {
                ForEach(team.joinRequests) { r in
                    HStack {
                        Text(r.name)
                        Text(TeamCrypto.fingerprint(r.device)).font(.body.monospaced()).foregroundStyle(ZTheme.orange.light)
                        Spacer()
                        Button(L("Từ chối", "Decline")) { team.deny(r) }
                        Button(L("Duyệt", "Approve")) { team.approve(r) }.disabled(team.state != .online)
                    }
                }
            }
        }
    }

    // MARK: Riêng tư

    private var privacy: some View {
        Section(L("Riêng tư", "Privacy")) {
            Text(L("zMac chỉ nối tới server bạn nhập. Tin và file được mã hoá trên máy trước khi gửi; server chỉ thấy ai online, ai gửi cho ai, kích thước và thời điểm, không đọc được nội dung hay tên file. Server giữ tin cho máy offline 7 ngày, file 7 ngày. Lịch sử chat lưu mã hoá trên máy (500 tin gần nhất). Khoá của máy nằm trong Keychain, không rời máy.",
                   "zMac only connects to the server you enter. Messages and files are encrypted on this Mac before they leave; the server sees who is online, who sends to whom, sizes and times, but not the content or file names. It keeps messages for offline Macs for 7 days, files for 7 days. Chat history is stored encrypted on this Mac (last 500 messages). This Mac's keys live in the Keychain and never leave it."))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("File nhận được lưu vào Downloads, có cờ như file tải từ trình duyệt (mở file chạy được thì macOS hỏi trước). zMac không tự mở file nào.",
                   "Received files go to Downloads, flagged like browser downloads (macOS asks before opening anything executable). zMac never opens files on its own."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
