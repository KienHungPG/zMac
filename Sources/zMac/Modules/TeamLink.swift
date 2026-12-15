import AppKit
import CryptoKit
import Network
import Observation
import Security
import SwiftUI

// TeamLink: nhắn tin, gõ cửa, gửi file tới notch của đồng đội qua một server relay tự dựng trên Cloudflare
// (cùng giao thức với các app notch khác dùng TeamLink v1, nên chung team được). Lõi mật mã: TeamLinkCore.swift.
// - Tắt sẵn. Chỉ nối tới đúng server người dùng nhập; tin và file mã hoá đầu cuối, server chỉ chuyển gói.
// - Một WebSocket theo sự kiện. Ngoại lệ duy nhất của quy tắc "không timer lặp": gửi "ping" 5 phút một lần (hẹn
//   một lần, leeway 30 s) khi đang nối, để server và mạng không cắt kết nối rảnh. Mất mạng thì chờ NWPathMonitor báo
//   có mạng; rớt thì thử lại sau 2, 4, 8… tới 300 giây (hẹn một lần).
// - Máy nhận chỉ hiện thẻ và lưu file (có cờ quarantine), không chạy gì, không mở file.

struct TeamFileInfo: Codable, Equatable {
    enum State: Codable, Equatable { case uploading, sent, downloading, saved, failed(String) }
    var name: String
    var size: Int
    var path: String?
    var state: State
}

struct TeamMessage: Identifiable, Equatable, Codable {
    let id: String
    let from: String
    let fromName: String
    /// Máy bên kia trong cuộc trò chuyện riêng. nil = cả team.
    let peer: String?
    var text: String
    let date: Date
    let mine: Bool
    var knock = false
    /// Mình gửi: máy đã nhận (nil = đang gửi).
    var delivered: [String]?
    /// Mình gửi: máy đang offline, server giữ tin tới khi họ vào lại (tối đa 7 ngày).
    var queued: [String] = []
    /// Bản sao admin chia sẻ lúc mình mới vào team.
    var shared = false
    /// Gõ cửa đã trả lời nhanh.
    var answered = false
    var file: TeamFileInfo?
}

/// Cấu hình team của máy này (UserDefaults, một khoá).
struct TeamConfig: Codable, Equatable {
    var server = ""
    var team = ""
    /// Mã máy admin, ghim lúc tạo team hoặc từ mã mời. Mọi bản ghi thành viên phải do máy này ký.
    var root = ""
    var name = ""
    /// Đã gửi yêu cầu tạo team, chưa nhận welcome.
    var creating = false
    /// Đang xin vào (đã dán mã mời hoặc đang chờ duyệt).
    var joining = false
    /// Bí mật trong mã mời, chỉ gửi ở lần nối đầu.
    var invite: String?
    /// Máy đã bị gỡ → thời điểm gỡ (ms).
    var revoked: [String: Int64] = [:]

    var hasTeam: Bool { !team.isEmpty && !root.isEmpty }
}

// MARK: - Lưu trữ

/// Cấu hình (UserDefaults), khoá máy (Keychain, một mục), lịch sử chat (file mã hoá trong Application Support).
@MainActor
enum TeamStore {
    #if DEBUG
    /// Chỉ `--team-selftest`: mọi thứ nằm trong thư mục này, không đụng Keychain hay defaults thật.
    static var directory: URL?
    #endif

    nonisolated private static let keychainService = "com.zmac.app.teamlink"
    nonisolated private static let keychainAccount = "identity"

    static func loadConfig() -> TeamConfig {
        #if DEBUG
        if let directory {
            let data = try? Data(contentsOf: directory.appendingPathComponent("config.json"))
            return data.flatMap { try? JSONDecoder().decode(TeamConfig.self, from: $0) } ?? TeamConfig()
        }
        #endif
        return Pref.codable("team.config", TeamConfig())
    }

    static func save(_ c: TeamConfig) {
        #if DEBUG
        if let directory {
            try? JSONEncoder().encode(c).write(to: directory.appendingPathComponent("config.json"))
            return
        }
        #endif
        Pref.setCodable("team.config", c)
    }

    enum IdentityResult { case found(TeamIdentity), missing, failed }

    static func readIdentity() -> IdentityResult {
        #if DEBUG
        if let directory {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("identity.json")) else { return .missing }
            return (try? JSONDecoder().decode([String: String].self, from: data)).flatMap(TeamIdentity.init(stored:))
                .map { .found($0) } ?? .failed
        }
        if UIPreview.active { return .missing }
        #endif
        return decode(copyKeychainItem())
    }

    /// Như `readIdentity()` nhưng chạm Keychain trên luồng nền, kết quả trả về trên main. Bản build mới bị macOS hỏi
    /// quyền Keychain: hộp thoại chờ người dùng bấm, đọc trên main thì cả app (menu bar, notch, Cài đặt) đứng hình.
    static func readIdentity(then done: @escaping @MainActor @Sendable (IdentityResult) -> Void) {
        #if DEBUG
        if directory != nil || UIPreview.active { done(readIdentity()); return }
        #endif
        DispatchQueue.global(qos: .userInitiated).async {
            let item = copyKeychainItem()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(decode(item)) } }
        }
    }

    nonisolated private static func copyKeychainItem() -> (status: OSStatus, data: Data?) {
        var out: CFTypeRef?
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: keychainAccount, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (status, out as? Data)
    }

    private static func decode(_ item: (status: OSStatus, data: Data?)) -> IdentityResult {
        switch item.status {
        case errSecSuccess:
            guard let data = item.data, let dict = try? JSONDecoder().decode([String: String].self, from: data),
                  let id = TeamIdentity(stored: dict) else { return .failed }
            return .found(id)
        case errSecItemNotFound: return .missing
        default: return .failed
        }
    }

    static func writeIdentity(_ id: TeamIdentity) -> Bool {
        guard let data = try? JSONEncoder().encode(id.stored) else { return false }
        #if DEBUG
        if let directory {
            let url = directory.appendingPathComponent("identity.json")
            guard (try? data.write(to: url)) != nil else { return false }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        }
        if UIPreview.active { return true }   // xem trước: không ghi Keychain
        #endif
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: keychainAccount, kSecValueData as String: data,
                                kSecAttrLabel as String: "zMac TeamLink"]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static var historyDirectory: URL {
        #if DEBUG
        if let directory { return directory.appendingPathComponent("history", isDirectory: true) }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zMac/TeamLink", isDirectory: true)
    }

    static var downloadsDirectory: URL {
        #if DEBUG
        if let directory { return directory.appendingPathComponent("downloads", isDirectory: true) }
        #endif
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }
}

/// Lịch sử chat của một team trên máy này: tối đa 500 tin, mã hoá ChaChaPoly bằng khoá suy từ khoá máy.
struct TeamHistoryFile {
    static let limit = 500

    struct Snapshot: Codable {
        var messages: [TeamMessage] = []
        var members: [TeamMember] = []
    }

    let url: URL
    private let scope: Data
    private let key: SymmetricKey

    init(directory: URL, server: String, team: String, root: String, identity: TeamIdentity) {
        scope = Data([server, team, root, identity.device].joined(separator: "\n").utf8)
        let hash = SHA256.hash(data: scope)
        url = directory.appendingPathComponent(hash.map { String(format: "%02x", $0) }.joined()).appendingPathExtension("history")
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: identity.agreeKey.rawRepresentation),
                                     salt: Data(hash), info: Data("zmac-teamlink-history-v1".utf8), outputByteCount: 32)
    }

    func load() throws -> Snapshot {
        let data: Data
        do { data = try Data(contentsOf: url) } catch let e as CocoaError where e.code == .fileReadNoSuchFile { return Snapshot() }
        let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: key, authenticating: scope)
        return try JSONDecoder().decode(Snapshot.self, from: plain)
    }

    func save(_ s: Snapshot) throws {
        let sealed = try ChaChaPoly.seal(JSONEncoder().encode(s), using: key, authenticating: scope)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try sealed.combined.write(to: url, options: [.atomic])
    }

    func delete() { try? FileManager.default.removeItem(at: url) }
}

// MARK: - Module

@MainActor @Observable
final class TeamModule: ZModule {
    static let id = "team"
    static var name: String { "TeamLink" }
    static let replaces = ""
    static let symbol = "person.2.wave.2.fill"
    static var summary: String {
        L("Nhắn tin, gõ cửa và gửi file tới notch của đồng đội ở bất cứ đâu. Mã hoá đầu cuối, qua server relay bạn tự dựng trên Cloudflare.",
          "Message, knock and send files to your teammates' notches wherever they are. End-to-end encrypted, through a relay you host on Cloudflare.")
    }
    static var defaultEnabled: Bool { false }

    static let quickReplies = [L("Đang bận, lát nữa nhé", "Busy, later please"), L("5 phút nữa", "In 5 minutes"),
                               L("Tới liền", "Coming")]

    enum State: Equatable {
        /// Chưa có team.
        case idle
        case connecting
        case online
        /// Đã xin vào, chờ admin duyệt.
        case waiting
        /// Mất kết nối, sẽ tự nối lại.
        case offline(String)
        /// Server từ chối (bị gỡ, mã mời hết hạn…): không tự nối lại.
        case stopped(String)
    }

    private(set) var config = TeamStore.loadConfig()
    private(set) var state: State = .idle
    /// Thành viên có chữ ký hợp lệ của admin, sắp theo tên.
    private(set) var members: [TeamMember] = []
    private(set) var online: Set<String> = []
    private(set) var joinRequests: [TeamJoinRequest] = []
    private(set) var messages: [TeamMessage] = []
    /// Số tin chưa đọc theo cuộc trò chuyện ("" = cả team, còn lại là mã máy).
    private(set) var unread: [String: Int] = [:]
    /// Admin: mã mời vừa tạo.
    private(set) var lastInvite: String?
    private(set) var identity: TeamIdentity?
    /// Lỗi đọc / ghi khoá, lịch sử, gửi file… để hiện trong Cài đặt.
    private(set) var notice: String?
    /// Cuộc trò chuyện đang mở trên notch. nil = cả team.
    var target: String? {
        didSet { if target != oldValue { markRead() } }
    }
    var drafts: [String: String] = [:]

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var retryDelay: TimeInterval = 2
    @ObservationIgnored private var retryWork: DispatchWorkItem?
    @ObservationIgnored private var pingTimer: DispatchSourceTimer?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var pathOK = true
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var history: TeamHistoryFile?
    @ObservationIgnored private var pendingInvite: (hash: String, secret: String)?
    @ObservationIgnored private var uploadWaiters: [String: (UploadTicket) -> Void] = [:]
    @ObservationIgnored private var running = false
    /// Đang đọc khoá trên luồng nền: những ai chờ kết quả. nil = không đọc.
    @ObservationIgnored private var identityWaiters: [@MainActor (TeamIdentity?) -> Void]?
    #if DEBUG
    /// Chỉ `--team-selftest`: in sự kiện ra stdout.
    @ObservationIgnored var trace: ((String) -> Void)?
    #endif

    enum UploadTicket { case ok(blob: String, token: String), refused(String), failed }

    init() {}

    func start() {
        running = true
        guard config.hasTeam else { state = .idle; return }
        startWatching()
        connect()
    }

    func stop() {
        running = false
        disconnect()
        stopWatching()
        for w in uploadWaiters.values { w(.failed) }
        uploadWaiters = [:]
        session?.invalidateAndCancel()
        session = nil
        history = nil
        messages = []
        members = []
        joinRequests = []
        unread = [:]
        state = .idle
        ModuleManager.shared.module(NotchModule.self)?.teamChanged()
    }

    // MARK: Thông tin

    var hasTeam: Bool { config.hasTeam }
    var device: String { identity?.device ?? "" }
    var isAdmin: Bool { hasTeam && !device.isEmpty && device == config.root }
    var fingerprint: String { device.isEmpty ? "" : TeamCrypto.fingerprint(device) }
    var displayName: String { members.first { $0.device == device }?.name ?? TeamWire.cleanName(config.name) }
    var totalUnread: Int { unread.values.reduce(0, +) }

    func name(of device: String) -> String {
        members.first { $0.device == device }?.name ?? String(device.prefix(6))
    }

    /// Thành viên khác (không gồm máy này), người đang online lên trước.
    var others: [TeamMember] {
        members.filter { $0.device != device }.sorted { a, b in
            let x = online.contains(a.device), y = online.contains(b.device)
            return x != y ? x : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    func conversation(_ peer: String?) -> [TeamMessage] { messages.filter { $0.peer == peer } }

    static func key(_ peer: String?) -> String { peer ?? "" }

    var draft: String {
        get { drafts[Self.key(target)] ?? "" }
        set { drafts[Self.key(target)] = newValue.isEmpty ? nil : newValue }
    }

    var statusText: String {
        switch state {
        case .idle: L("Chưa vào team", "Not in a team")
        case .connecting: L("Đang nối…", "Connecting…")
        case .online: L("Đang online", "Online")
        case .waiting: L("Chờ admin duyệt", "Waiting for the admin")
        case .offline(let why), .stopped(let why): why
        }
    }

    // MARK: Khoá máy

    /// Đọc khoá trong Keychain; chưa có thì tạo. Chặn luồng chính: chỉ dùng ngay sau thao tác của người dùng
    /// (tạo / vào team). Lúc mở app, nối lại, mở Cài đặt thì dùng `loadIdentityInBackground`.
    @discardableResult
    func loadIdentity() -> TeamIdentity? {
        if let identity { return identity }
        return apply(TeamStore.readIdentity())
    }

    /// Đọc khoá trên luồng nền (macOS có thể đang hỏi quyền Keychain), xong gọi `done` trên main.
    func loadIdentityInBackground(_ done: (@MainActor (TeamIdentity?) -> Void)? = nil) {
        if let identity { done?(identity); return }
        if identityWaiters != nil {
            if let done { identityWaiters?.append(done) }
            return
        }
        identityWaiters = done.map { [$0] } ?? []
        TeamStore.readIdentity { [weak self] result in
            guard let self else { return }
            let id = self.apply(result)
            let waiters = self.identityWaiters ?? []
            self.identityWaiters = nil
            for w in waiters { w(id) }
        }
    }

    private func apply(_ result: TeamStore.IdentityResult) -> TeamIdentity? {
        if let identity { return identity }
        switch result {
        case .found(let id):
            identity = id
        case .missing:
            let id = TeamIdentity.generate()
            guard TeamStore.writeIdentity(id) else {
                notice = L("Không lưu được khoá máy vào Keychain.", "Couldn't save this Mac's key to the Keychain.")
                return nil
            }
            identity = id
        case .failed:
            notice = L("Không đọc được khoá máy trong Keychain. Mở lại Cài đặt và chọn Cho phép.",
                       "Couldn't read this Mac's key from the Keychain. Reopen Settings and choose Allow.")
            return nil
        }
        return identity
    }

    // MARK: Tạo / vào / rời team

    /// Tạo team mới, máy này là admin. Trả lỗi để hiện ngay nếu nhập sai.
    func createTeam(server: String, team: String, name: String) -> String? {
        let t = team.trimmingCharacters(in: .whitespaces).lowercased()
        let s = server.trimmingCharacters(in: .whitespaces)
        guard TeamWire.isTeamID(t) else {
            return L("Mã team gồm chữ thường, số và gạch nối, 3 đến 64 ký tự.", "Team IDs use lowercase letters, digits and dashes, 3 to 64 characters.")
        }
        guard TeamWire.endpoint(server: s, team: t) != nil else {
            return L("Server phải bắt đầu bằng wss:// (hoặc ws:// khi thử trên máy).", "The server must start with wss:// (or ws:// for local testing).")
        }
        guard let me = loadIdentity() else { return notice }
        reset(TeamConfig(server: s, team: t, root: me.device, name: TeamWire.cleanName(name), creating: true))
        return nil
    }

    /// Vào team bằng mã mời. Admin duyệt xong mới thành thành viên.
    func join(code: String, name: String) -> String? {
        guard let inv = TeamInvite.parse(code) else { return L("Mã mời không hợp lệ.", "That invite code isn't valid.") }
        guard loadIdentity() != nil else { return notice }
        reset(TeamConfig(server: inv.s, team: inv.t, root: inv.r, name: TeamWire.cleanName(name), joining: true, invite: inv.k))
        return nil
    }

    /// Rời team trên máy này: xoá cấu hình và lịch sử chat (khoá máy giữ nguyên). Admin rời thì team không còn ai duyệt.
    func leaveTeam() {
        history?.delete()
        reset(TeamConfig(name: config.name))
    }

    private func reset(_ c: TeamConfig) {
        disconnect()
        history = nil
        config = c
        TeamStore.save(c)
        members = []; messages = []; joinRequests = []; unread = [:]; drafts = [:]
        lastInvite = nil; target = nil; notice = nil; online = []
        ModuleManager.shared.module(NotchModule.self)?.teamChanged()
        guard running else { return }
        if c.hasTeam {
            startWatching()
            retryDelay = 2
            connect()
        } else {
            stopWatching()
            state = .idle
        }
    }

    /// Nối lại ngay (nút trong Cài đặt).
    func reconnect() {
        guard running, config.hasTeam else { return }
        disconnect()
        retryDelay = 2
        connect()
    }

    private func save() { TeamStore.save(config) }

    // MARK: Kết nối

    private func connect() {
        retryWork?.cancel()
        retryWork = nil
        guard running, socket == nil, config.hasTeam else { return }
        guard let url = TeamWire.endpoint(server: config.server, team: config.team) else {
            state = .stopped(L("Địa chỉ server không hợp lệ", "Invalid server address"))
            return
        }
        guard let me = identity else {
            // Chưa có khoá: đọc trên luồng nền rồi nối, app vẫn chạy trong lúc macOS hỏi quyền Keychain.
            state = .connecting
            loadIdentityInBackground { [weak self] id in
                guard let self, self.running, self.socket == nil else { return }
                if id == nil { self.state = .stopped(self.notice ?? "Keychain") } else { self.connect() }
            }
            return
        }
        loadHistory(me)
        generation += 1
        let gen = generation
        state = .connecting
        let s = session ?? URLSession(configuration: .ephemeral)
        session = s
        let task = s.webSocketTask(with: url)
        task.maximumMessageSize = 1 << 20
        socket = task
        task.resume()
        receive(task, gen: gen)
        note("nối \(url.absoluteString)")
    }

    private func receive(_ task: URLSessionWebSocketTask, gen: Int) {
        task.receive { [weak self] result in
            var text: String?
            var failed = false
            switch result {
            case .success(.string(let s)): text = s
            case .success: break
            case .failure: failed = true
            }
            let code = task.closeCode.rawValue
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    if failed { self.dropped(code: code); return }
                    if let text, let frame = TeamFrame.parse(text) { self.handle(frame) }
                    if gen == self.generation { self.receive(task, gen: gen) }
                }
            }
        }
    }

    private func send(_ type: String, _ fields: [String: Any] = [:]) {
        guard let s = TeamFrame.encode(type, fields) else { return }
        socket?.send(.string(s)) { _ in }
    }

    private func dropped(code: Int) {
        disconnect()
        guard running, config.hasTeam else { return }
        if case .stopped = state { return }
        if code == 4001 {
            state = .stopped(L("Máy này vừa nối từ chỗ khác", "This Mac connected from somewhere else"))
            return
        }
        state = .offline(L("Mất kết nối", "Disconnected"))
        note("rớt kết nối (\(code)), thử lại sau \(Int(retryDelay)) s")
        guard pathOK else { return }   // có mạng lại thì NWPathMonitor báo
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.connect() } }
        retryWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: w)
        retryDelay = min(retryDelay * 2, 300)
    }

    private func disconnect() {
        generation += 1
        retryWork?.cancel(); retryWork = nil
        pingTimer?.cancel(); pingTimer = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        online = []
        pendingInvite = nil
    }

    /// Giữ kết nối: "ping" 5 phút một lần (server trả "pong" mà không phải thức dậy). Hẹn một lần, tới giờ thì hẹn tiếp.
    private func schedulePing() {
        pingTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 300, repeating: .never, leeway: .seconds(30))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .online || self.state == .waiting else { return }
                self.socket?.send(.string("ping")) { _ in }
                self.schedulePing()
            }
        }
        t.resume()
        pingTimer = t
    }

    /// Có mạng lại / máy thức dậy thì nối lại ngay.
    private func startWatching() {
        if pathMonitor == nil {
            let m = NWPathMonitor()
            m.pathUpdateHandler = { [weak self] p in
                let ok = p.status == .satisfied
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, ok != self.pathOK else { return }
                        self.pathOK = ok
                        if ok, self.socket == nil, self.retryable { self.retryDelay = 2; self.connect() }
                    }
                }
            }
            m.start(queue: DispatchQueue(label: "zmac.teamlink.path"))
            pathMonitor = m
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Sau khi ngủ, socket cũ thường đã chết mà URLSession chưa biết.
                    guard let self, self.retryable else { return }
                    self.reconnect()
                }
            }
        }
    }

    private func stopWatching() {
        pathMonitor?.cancel()
        pathMonitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    private var retryable: Bool {
        guard running, config.hasTeam else { return false }
        if case .stopped = state { return false }
        return true
    }

    // MARK: Gói từ server

    private func handle(_ frame: TeamFrame) {
        guard let me = identity else { return }
        switch frame {
        case .challenge(let nonce):
            var f: [String: Any] = ["device": me.device, "sign": me.signPub,
                                    "sig": me.sign(TeamCrypto.helloText(team: config.team, nonce: nonce))]
            if config.creating {
                f["create"] = TeamCrypto.memberRecord(team: config.team, device: me.device, name: TeamWire.cleanName(config.name),
                                                      sign: me.signPub, agree: me.agreePub, admin: me).json
            }
            if config.joining {
                if let k = config.invite { f["invite"] = k }
                f["join"] = ["name": TeamWire.cleanName(config.name), "agree": me.agreePub]
            }
            send("hello", f)
        case .welcome(_, let root):
            guard root == config.root else {
                state = .stopped(L("Admin của team không khớp mã mời", "The team's admin doesn't match the invite"))
                disconnect()
                return
            }
            if config.creating || config.joining || config.invite != nil {
                config.creating = false; config.joining = false; config.invite = nil
                save()
            }
            state = .online
            retryDelay = 2
            schedulePing()
            note("online, mã máy \(me.device)")
        case .pending:
            // Server đã lưu yêu cầu: lần nối sau chỉ cần chờ duyệt, không gửi lại bí mật mời.
            if config.invite != nil { config.invite = nil; save() }
            state = .waiting
            schedulePing()
            note("chờ duyệt, vân tay \(fingerprint)")
        case .members(let list):
            members = TeamCrypto.verifiedMembers(list, team: config.team, root: config.root, revoked: config.revoked)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            joinRequests.removeAll { r in members.contains { $0.device == r.device } }
            if let t = target, !members.contains(where: { $0.device == t }) { target = nil }
            saveHistory()
            note("thành viên: " + members.map { "\($0.name) (\($0.device))" }.joined(separator: ", "))
        case .presence(let list):
            online = Set(list)
        case .message(let env):
            receive(env, me: me)
        case .sent(let id, let delivered, let queued):
            guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
            messages[i].delivered = delivered
            messages[i].queued = queued
            saveHistory()
            note("đã tới: \(delivered.map(name(of:)).joined(separator: ", ")) | chờ: \(queued.map(name(of:)).joined(separator: ", "))")
        case .uploadTicket(let blob, let token, let rid):
            if let rid, let w = uploadWaiters.removeValue(forKey: rid) { w(.ok(blob: blob, token: token)) }
        case .joinRequest(let r):
            guard isAdmin, TeamCrypto.deviceID(signPub: r.sign) == r.device, !members.contains(where: { $0.device == r.device })
            else { return }
            let req = TeamJoinRequest(device: r.device, name: TeamWire.cleanName(r.name), sign: r.sign, agree: r.agree)
            if !joinRequests.contains(where: { $0.device == req.device }) { joinRequests.append(req) }
            note("\(req.name) xin vào, vân tay \(TeamCrypto.fingerprint(req.device))")
            alert(title: L("\(req.name) muốn vào team", "\(req.name) wants to join"),
                  detail: L("Vân tay \(TeamCrypto.fingerprint(req.device)). Duyệt trong Cài đặt → TeamLink.",
                            "Fingerprint \(TeamCrypto.fingerprint(req.device)). Review it in Settings → TeamLink."),
                  symbol: "person.badge.plus", tint: ZTheme.blue.light, peer: nil, seconds: 30)
            #if DEBUG
            if autoApprove { approve(req) }
            #endif
        case .joinClosed(let d):
            joinRequests.removeAll { $0.device == d }
        case .inviteOK(let hash):
            guard let p = pendingInvite, p.hash == hash else { return }
            lastInvite = TeamInvite(s: config.server, t: config.team, k: p.secret, r: config.root).code
            pendingInvite = nil
            note("mã mời: \(lastInvite ?? "")")
        case .removed(let r):
            guard let admin = members.first(where: { $0.device == config.root }),
                  TeamCrypto.verify(signPub: admin.sign, text: TeamCrypto.removalText(team: config.team, device: r.device, ts: r.ts),
                                    sig: r.sig) else { return }
            config.revoked[r.device] = max(config.revoked[r.device] ?? 0, r.ts)
            save()
            members.removeAll { $0.device == r.device }
            if target == r.device { target = nil }
            saveHistory()
            if r.device == me.device {
                state = .stopped(L("Bạn đã bị gỡ khỏi team", "You were removed from the team"))
                disconnect()
            }
        case .error(let code, let rid):
            if code.hasPrefix("quota") {
                if let rid, let w = uploadWaiters.removeValue(forKey: rid) {
                    w(.refused(code == "quota_team" ? L("Team đã hết hạn mức tải file hôm nay", "The team reached today's file limit")
                                                   : L("Server đã hết hạn mức tải file hôm nay", "The server reached today's file limit")))
                }
                return
            }
            note("lỗi: \(code)")
            // Duyệt trùng, bản gỡ hỏng: không đóng kết nối.
            if ["bad_member", "bad_removal"].contains(code) { return }
            state = .stopped(Self.errorText(code))
            disconnect()
        }
    }

    static func errorText(_ code: String) -> String {
        switch code {
        case "team_exists": L("Mã team này đã có người dùng", "That team ID is taken")
        case "invite_invalid": L("Mã mời đã dùng hoặc hết hạn", "The invite was used or has expired")
        case "denied": L("Admin đã từ chối", "The admin declined")
        case "no_team": L("Team chưa được tạo", "The team doesn't exist")
        case "unauthorized": L("Máy này không có trong team", "This Mac isn't in the team")
        default: L("Server từ chối: \(code)", "Server refused: \(code)")
        }
    }

    // MARK: Tin đến

    private func receive(_ env: TeamEnvelope, me: TeamIdentity) {
        // Đã xử lý (kể cả không mở được) thì báo server xoá khỏi hàng đợi.
        defer { send("ack", ["id": env.id]) }
        guard !messages.contains(where: { $0.id == env.id }), TeamWire.isMessageID(env.id),
              let sender = members.first(where: { $0.device == env.from }), sender.device != me.device,
              let plain = try? TeamCrypto.open(env, team: config.team, me: me, sender: sender),
              let body = TeamBody.parse(plain) else { return }
        let date = Date(timeIntervalSince1970: Double(env.ts) / 1000)
        switch body {
        case .history(let rows):
            // Chỉ nhận từ admin, gửi riêng cho máy này.
            guard sender.device == config.root, env.keys.count == 1 else { return }
            merge(rows.map {
                TeamMessage(id: $0.id, from: $0.from, fromName: String($0.name.prefix(TeamWire.maxName)), peer: nil,
                            text: String($0.text.prefix(TeamWire.maxText)), date: $0.date, mine: $0.from == me.device,
                            delivered: [], shared: true)
            })
            saveHistory()
            note("nhận \(rows.count) tin cũ từ admin")
        case .text(let raw, let knock, let flag):
            let text = String(raw.prefix(TeamWire.maxText))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let direct = TeamBody.isDirect(flag: flag, knock: knock, recipients: env.keys.count, teamSize: members.count)
            let m = TeamMessage(id: env.id, from: sender.device, fromName: sender.name, peer: direct ? sender.device : nil,
                                text: text, date: date, mine: false, knock: knock)
            append(m)
            note("[\(sender.name)]\(knock ? " gõ cửa:" : "") \(text)")
            arrived(m, title: knock ? L("\(sender.name) gõ cửa", "\(sender.name) is knocking") : sender.name,
                    detail: text, symbol: knock ? "hand.wave.fill" : "bubble.left.fill",
                    tint: knock ? Color(hex: 0xFFD60A) : ZTheme.blue.light, seconds: knock ? 20 : 8)
        case .file(let name, let size, let blob, let key, let flag):
            let direct = TeamBody.isDirect(flag: flag, knock: false, recipients: env.keys.count, teamSize: members.count)
            var m = TeamMessage(id: env.id, from: sender.device, fromName: sender.name, peer: direct ? sender.device : nil,
                                text: "", date: date, mine: false)
            m.file = TeamFileInfo(name: TeamBody.safeFileName(name), size: size, path: nil, state: .downloading)
            append(m)
            download(id: env.id, blob: blob, key: key, sender: sender)
        }
    }

    /// Tin mới: đang xem đúng cuộc trò chuyện thì thôi; không thì tăng số chưa đọc và hiện thẻ trên notch.
    private func arrived(_ m: TeamMessage, title: String, detail: String, symbol: String, tint: Color, seconds: Double) {
        if isVisible(m.peer) { return }
        unread[Self.key(m.peer), default: 0] += 1
        alert(title: title, detail: detail.replacingOccurrences(of: "\n", with: " "), symbol: symbol, tint: tint,
              peer: m.peer, seconds: seconds)
    }

    private func isVisible(_ peer: String?) -> Bool {
        ModuleManager.shared.module(NotchModule.self)?.isShowingTeam == true && target == peer
    }

    private func alert(title: String, detail: String, symbol: String, tint: Color, peer: String?, seconds: Double) {
        ModuleManager.shared.module(NotchModule.self)?.showTeamAlert(
            NotchAlert(symbol: symbol, tint: tint, title: title, value: "", detail: detail, opensTeam: true, teamPeer: peer),
            seconds: seconds)
    }

    /// Đang xem cuộc trò chuyện trên notch: xoá số chưa đọc.
    func markRead() {
        guard isVisible(target) else { return }
        unread.removeValue(forKey: Self.key(target))
    }

    // MARK: Gửi

    private func recipients(_ peer: String?) -> [TeamMember] {
        if let peer { return members.filter { $0.device == peer } }
        return members.filter { $0.device != device }
    }

    var canSend: Bool { state == .online && !recipients(target).isEmpty }

    @discardableResult
    func sendDraft() -> Bool {
        let text = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(TeamWire.maxText))
        guard !text.isEmpty, sendText(text, to: target) else { return false }
        draft = ""
        return true
    }

    @discardableResult
    func sendText(_ text: String, to peer: String?, knock: Bool = false) -> Bool {
        let body = TeamBody.encode(text: text, knock: knock, direct: peer != nil)
        return post(body, to: recipients(peer)) { id in
            TeamMessage(id: id, from: self.device, fromName: self.displayName, peer: peer, text: text, date: Date(),
                        mine: true, knock: knock)
        }
    }

    /// Gõ cửa người đang chọn: thẻ vàng ở lâu hơn, người nhận có nút trả lời nhanh.
    func knock() {
        guard let peer = target else { return }
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = String((typed.isEmpty ? L("Rảnh không?", "Got a minute?") : typed).prefix(TeamWire.maxText))
        if sendText(text, to: peer, knock: true) { draft = "" }
    }

    /// Trả lời nhanh lời gõ cửa.
    func quickReply(_ text: String, to m: TeamMessage) {
        guard sendText(text, to: m.from) else { return }
        if let i = messages.firstIndex(where: { $0.id == m.id }) {
            messages[i].answered = true
            saveHistory()
        }
    }

    @discardableResult
    private func post(_ body: [UInt8], to: [TeamMember], row: (String) -> TeamMessage) -> Bool {
        guard state == .online, socket != nil, let me = identity, !to.isEmpty, to.count <= TeamWire.maxRecipients else { return false }
        let id = TeamCrypto.randomHex(6)
        guard let env = try? TeamCrypto.seal(body, team: config.team, id: id, me: me, to: to) else { return false }
        send("msg", ["env": env.json])
        append(row(id))
        return true
    }

    // MARK: File

    var canSendFile: Bool { canSend }

    /// Chọn file rồi gửi cho cuộc trò chuyện đang mở. Thu notch trước (cửa sổ notch phủ lên hộp chọn file).
    func chooseFile() {
        guard canSendFile else { return }
        let peer = target
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = peer.map { L("Gửi file cho \(name(of: $0))", "Send a file to \(name(of: $0))") }
            ?? L("Gửi file cho cả team", "Send a file to the whole team")
        ModuleManager.shared.module(NotchModule.self)?.setOpen(false)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                self?.sendFile(url, to: peer)
            }
        }
    }

    /// Mã hoá file bằng khoá riêng, tải bản mã lên server, rồi gửi khoá file trong tin đã mã hoá.
    func sendFile(_ url: URL, to peer: String?) {
        let name = String(url.lastPathComponent.prefix(200))
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let localID = "local-" + TeamCrypto.randomHex(4)
        var row = TeamMessage(id: localID, from: device, fromName: displayName, peer: peer, text: "", date: Date(), mine: true)
        row.file = TeamFileInfo(name: name, size: size, path: url.path, state: .uploading)
        guard size > 0, size <= TeamWire.maxFile else {
            row.file?.state = .failed(L("File phải nhỏ hơn 90 MB", "Files must be under 90 MB"))
            append(row)
            return
        }
        append(row)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let fail: (String) -> Void = { why in self.updateFile(localID) { $0.state = .failed(why) } }
            let sealed = await Task.detached { () -> (Data, String)? in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      let s = try? TeamCrypto.sealFile(data) else { return nil }
                return (s.sealed, s.key)
            }.value
            guard let sealed else { return fail(L("Không đọc được file", "Couldn't read the file")) }
            let (box, key) = sealed
            let ticket: (blob: String, token: String)
            switch await self.requestUpload(size: box.count) {
            case .ok(let b, let t): ticket = (b, t)
            case .refused(let why): return fail(why)
            case .failed: return fail(L("Server không cấp vé tải lên", "The server didn't allow the upload"))
            }
            let base = TeamWire.httpBase(server: self.config.server)
            guard let put = URL(string: "\(base)/blob/\(self.config.team)/\(ticket.blob)?t=\(ticket.token)"),
                  let http = self.session else { return fail("URL") }
            var req = URLRequest(url: put)
            req.httpMethod = "PUT"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let status = (try? await http.upload(for: req, from: box).1 as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 201 else { return fail(L("Tải lên lỗi (\(status))", "Upload failed (\(status))")) }
            let body = TeamBody.encode(file: name, size: size, blob: ticket.blob, key: key, direct: peer != nil)
            let sent = self.post(body, to: self.recipients(peer)) { id in
                var m = TeamMessage(id: id, from: self.device, fromName: self.displayName, peer: peer, text: "", date: Date(), mine: true)
                m.file = TeamFileInfo(name: name, size: size, path: url.path, state: .sent)
                return m
            }
            if sent {
                self.messages.removeAll { $0.id == localID }
                self.saveHistory()
                self.note("đã gửi file \(name)")
            } else {
                fail(L("Không gửi được", "Couldn't send"))
            }
        }
    }

    private func requestUpload(size: Int) async -> UploadTicket {
        let rid = TeamCrypto.randomHex(8)
        return await withCheckedContinuation { c in
            uploadWaiters[rid] = { c.resume(returning: $0) }
            send("upload.request", ["size": size, "rid": rid])
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                MainActor.assumeIsolated { self?.uploadWaiters.removeValue(forKey: rid)?(.failed) }
            }
        }
    }

    /// File đến: tải bản mã, giải mã, lưu vào Downloads với cờ quarantine (mở file chạy được thì macOS hỏi trước).
    private func download(id: String, blob: String, key: String, sender: TeamMember) {
        let base = TeamWire.httpBase(server: config.server)
        guard let url = URL(string: "\(base)/blob/\(config.team)/\(blob)"), let http = session,
              let fileName = messages.first(where: { $0.id == id })?.file?.name else { return }
        let folder = TeamStore.downloadsDirectory
        Task { @MainActor [weak self] in
            let fail: (String) -> Void = { why in self?.updateFile(id) { $0.state = .failed(why) } }
            let got = try? await http.data(from: url)
            guard let data = got?.0, (got?.1 as? HTTPURLResponse)?.statusCode == 200 else {
                return fail(L("Không tải được (file chỉ giữ 7 ngày)", "Couldn't download (files are kept for 7 days)"))
            }
            let saved = await Task.detached { () -> URL? in
                guard let plain = try? TeamCrypto.openFile(data, key: key) else { return nil }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var dest = TeamModule.unique(folder.appendingPathComponent(fileName))
                guard (try? plain.write(to: dest, options: [.withoutOverwriting])) != nil else { return nil }
                var q = URLResourceValues()
                q.quarantineProperties = [kLSQuarantineAgentNameKey as String: "zMac TeamLink",
                                          kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
                try? dest.setResourceValues(q)
                return dest
            }.value
            guard let self else { return }
            guard let saved else { return fail(L("Không giải mã hoặc không lưu được", "Couldn't decrypt or save it")) }
            self.updateFile(id) { $0.state = .saved; $0.path = saved.path }
            self.note("nhận file \(saved.lastPathComponent) từ \(sender.name)")
            if let m = self.messages.first(where: { $0.id == id }) {
                self.arrived(m, title: L("\(sender.name) gửi file", "\(sender.name) sent a file"), detail: saved.lastPathComponent,
                             symbol: "doc.fill", tint: ZTheme.blue.light, seconds: 10)
            }
        }
    }

    nonisolated static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        for i in 2...999 {
            let next = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)")
            if !fm.fileExists(atPath: next.path) { return next }
        }
        return dir.appendingPathComponent("\(stem) \(TeamCrypto.randomHex(3))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    private func updateFile(_ id: String, _ change: (inout TeamFileInfo) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }), messages[i].file != nil else { return }
        change(&messages[i].file!)
        saveHistory()
    }

    /// Hiện file đã nhận / đã gửi trong Finder (không mở file).
    func reveal(_ m: TeamMessage) {
        guard let p = m.file?.path, FileManager.default.fileExists(atPath: p) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }

    // MARK: Admin

    /// Mã mời dùng được cho nhiều người trong 24 giờ.
    func makeInvite() {
        guard isAdmin, state == .online else { return }
        let secret = TeamInvite.newSecret()
        let hash = TeamInvite.hash(secret)
        pendingInvite = (hash, secret)
        lastInvite = nil
        send("invite.create", ["hash": hash, "exp": TeamWire.nowMS() + 24 * 3600 * 1000])
    }

    func approve(_ req: TeamJoinRequest) {
        guard isAdmin, state == .online, let me = identity else { return }
        let rec = TeamCrypto.memberRecord(team: config.team, device: req.device, name: req.name, sign: req.sign,
                                          agree: req.agree, admin: me)
        send("member.add", ["member": rec.json])
    }

    func deny(_ req: TeamJoinRequest) {
        guard isAdmin else { return }
        send("join.deny", ["device": req.device])
        joinRequests.removeAll { $0.device == req.device }
    }

    func remove(_ m: TeamMember) {
        guard isAdmin, state == .online, let me = identity, m.device != me.device else { return }
        let r = TeamCrypto.removal(team: config.team, device: m.device, admin: me)
        send("member.remove", ["removal": ["device": r.device, "ts": r.ts, "sig": r.sig]])
    }

    // MARK: Lịch sử trên máy

    private func loadHistory(_ me: TeamIdentity) {
        guard history == nil, !config.joining, !config.creating else { return }
        let store = TeamHistoryFile(directory: TeamStore.historyDirectory, server: config.server, team: config.team,
                                    root: config.root, identity: me)
        do {
            let s = try store.load()
            history = store
            if members.isEmpty {
                members = TeamCrypto.verifiedMembers(s.members, team: config.team, root: config.root, revoked: config.revoked)
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            merge(s.messages.map { row in
                var m = row
                if m.mine && m.delivered == nil { m.delivered = [] }
                if m.file?.state == .uploading || m.file?.state == .downloading {
                    m.file?.state = .failed(L("Truyền file bị gián đoạn", "The transfer was interrupted"))
                }
                return m
            })
        } catch {
            notice = L("Không mở được lịch sử chat trên máy này.", "Couldn't open the chat history on this Mac.")
        }
    }

    private func saveHistory() {
        if history == nil, let me = identity, !config.joining, !config.creating, config.hasTeam {
            // Vừa được duyệt / vừa tạo team: bắt đầu ghi lịch sử từ đây.
            history = TeamHistoryFile(directory: TeamStore.historyDirectory, server: config.server, team: config.team,
                                      root: config.root, identity: me)
        }
        guard let history else { return }
        do {
            try history.save(.init(messages: messages.filter { !$0.id.hasPrefix("local-") }, members: members))
        } catch {
            notice = L("Không lưu được lịch sử chat trên máy này.", "Couldn't save the chat history on this Mac.")
        }
    }

    private func append(_ m: TeamMessage) {
        merge([m])
        saveHistory()
    }

    private func merge(_ rows: [TeamMessage]) {
        var ids = Set(messages.map(\.id))
        let fresh = rows.filter { ids.insert($0.id).inserted }
        guard !fresh.isEmpty else { return }
        let sorted = (messages + fresh).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        messages = Array(sorted.suffix(TeamHistoryFile.limit))
    }

    // MARK: Mở trên notch

    /// Mở notch ở tab TeamLink, đúng cuộc trò chuyện.
    func open(_ peer: String?) {
        if let peer, !members.contains(where: { $0.device == peer }) { target = nil } else { target = peer }
        ModuleManager.shared.module(NotchModule.self)?.openTeam()
        markRead()
    }

    private func note(_ s: @autoclosure () -> String) {
        #if DEBUG
        trace?(s())
        #endif
    }

    #if DEBUG
    @ObservationIgnored var autoApprove = false
    #endif

    // MARK: Cài đặt

    func settingsView() -> AnyView {
        moduleForm { TeamSettingsView(team: self) }
    }

    func quickView() -> AnyView? {
        guard config.hasTeam else { return nil }
        return AnyView(TeamQuickView(team: self))
    }

    static func diagnose() {
        let c = TeamStore.loadConfig()
        guard c.hasTeam else { print("  teamlink: chưa vào team"); return }
        print("  teamlink: team \(c.team) @ \(c.server), admin \(c.root)\(c.joining ? ", đang xin vào" : "")")
    }
}

#if DEBUG
// MARK: - Xem trước (--render-ui)

extension TeamModule {
    /// Dữ liệu mẫu cho `--render-ui`: máy này là admin, team ba người, đang nhắn riêng với Minh. `joined: false` = chưa có team.
    func previewSample(joined: Bool = true) {
        let me = TeamIdentity.generate(), lan = TeamIdentity.generate(), minh = TeamIdentity.generate()
        identity = me
        guard joined else {
            config = TeamConfig(name: "MacBook của Hưng")
            members = []; messages = []; online = []; unread = [:]; state = .idle; target = nil
            return
        }
        config = TeamConfig(server: "wss://team-link.example.workers.dev", team: "antbuddy", root: me.device, name: "Hưng")
        let rec = { (x: TeamIdentity, n: String) in
            TeamCrypto.memberRecord(team: "antbuddy", device: x.device, name: n, sign: x.signPub, agree: x.agreePub, admin: me)
        }
        members = [rec(me, "Hưng"), rec(lan, "Lan"), rec(minh, "Minh")]
        online = [me.device, lan.device, minh.device]
        state = .online
        let base = Date().addingTimeInterval(-3600)
        func at(_ m: Double) -> Date { base.addingTimeInterval(m * 60) }
        var file = TeamMessage(id: "m3", from: me.device, fromName: "Hưng", peer: minh.device, text: "", date: at(3), mine: true,
                               delivered: [minh.device])
        file.file = TeamFileInfo(name: "slide-demo.pdf", size: 2_400_000, path: "/tmp/slide-demo.pdf", state: .sent)
        messages = [
            TeamMessage(id: "m0", from: lan.device, fromName: "Lan", peer: nil, text: "Chiều nay demo lúc 3 giờ nhé", date: at(0), mine: false),
            TeamMessage(id: "m1", from: minh.device, fromName: "Minh", peer: minh.device, text: "Slide xong chưa?", date: at(1), mine: false),
            TeamMessage(id: "m2", from: me.device, fromName: "Hưng", peer: minh.device, text: "Ok, mình mang slide", date: at(2),
                        mine: true, delivered: [minh.device]),
            file,
            TeamMessage(id: "m4", from: minh.device, fromName: "Minh", peer: minh.device, text: "Ra họp 5 phút không?", date: at(6),
                        mine: false, knock: true),
        ]
        joinRequests = [TeamJoinRequest(device: "5e0897805444f52e", name: "Tuấn", sign: "", agree: "")]
        lastInvite = TeamInvite(s: config.server, t: config.team, k: String(repeating: "ab", count: 16), r: me.device).code
        unread = ["": 1]
        target = minh.device
    }
}

// MARK: - Thử không cần giao diện

extension TeamModule {
    /// `zMac --team-selftest THƯ_MỤC GIÂY create SERVER TEAM | join MÃ | listen [--approve] [--invite] [--say CHỮ]
    /// [--to MÃ_MÁY] [--knock CHỮ] [--file ĐƯỜNG_DẪN]`. Khoá, cấu hình, lịch sử, file nhận nằm trong THƯ_MỤC
    /// (không đụng Keychain hay defaults thật). In sự kiện ra stdout.
    static func selfTest(_ args: [String]) {
        guard args.count >= 3 else { print("thiếu tham số"); return }
        let dir = URL(fileURLWithPath: args[0], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TeamStore.directory = dir
        let seconds = Double(args[1]) ?? 10
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + 1 else { return nil }
            return args[i + 1]
        }
        let m = TeamModule()
        m.trace = { print("team: \($0)"); fflush(stdout) }
        m.autoApprove = args.contains("--approve")
        let name = value("--name") ?? "zmac-selftest"
        m.running = true
        switch args[2] {
        case "create":
            guard args.count >= 5 else { print("create SERVER TEAM"); return }
            if let e = m.createTeam(server: args[3], team: args[4], name: name) { print("lỗi:", e); return }
        case "join":
            guard args.count >= 4 else { print("join MÃ"); return }
            if let e = m.join(code: args[3], name: name) { print("lỗi:", e); return }
        default:
            m.start()
        }
        var acted = false
        let poll = DispatchSource.makeTimerSource(queue: .main)   // chỉ trong selftest
        poll.schedule(deadline: .now() + 0.5, repeating: 0.5)
        poll.setEventHandler {
            MainActor.assumeIsolated {
                guard !acted, m.state == .online, !m.members.isEmpty else { return }
                acted = true
                if args.contains("--invite") { m.makeInvite() }
                let to = value("--to")
                m.target = to
                if let s = value("--say") { print("team: gửi \(m.sendText(s, to: to) ? "được" : "không được")") }
                if let k = value("--knock") { m.draft = k; m.knock() }
                if let f = value("--file") { m.sendFile(URL(fileURLWithPath: f), to: to) }
            }
        }
        poll.resume()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        poll.cancel()
        print("team: hết giờ, trạng thái \(m.statusText), \(m.messages.count) tin, \(m.members.count) thành viên")
        m.stop()
        TeamStore.directory = nil
    }
}
#endif
