import CryptoKit
import Foundation

// Lõi giao thức TeamLink v1 (server relay Cloudflare, mã nguồn MIT: github.com/letoan1/notch-app, server/team-link).
// Hàm thuần, không mạng, không Keychain: có test (TeamLinkTests).
// Ed25519 ký, X25519 + HKDF-SHA256 bọc khoá tin cho từng người nhận, ChaChaPoly mã hoá nội dung và file.

/// Chuỗi cố định của giao thức. Chữ ký và khoá được tính trên đúng từng byte này: đổi một ký tự là không nói chuyện
/// được với các máy khác trong team nữa.
enum TeamWire {
    static let hello = "roost-hello-v1"
    static let member = "roost-member-v1"
    static let removal = "roost-remove-v1"
    static let envelope = "roost-msg-v1"
    static let wrap = "roost-wrap-v1"
    static let body = "roost-body-v1"
    static let invitePrefix = "roost-team:"

    static let maxText = 2000
    /// File gốc tối đa 90 MB (sau khi mã hoá vẫn dưới 95 MB server nhận).
    static let maxFile = 90 * 1024 * 1024
    static let maxRecipients = 200
    static let maxName = 40

    static func isTeamID(_ s: String) -> Bool { matches(s, "^[a-z0-9-]{3,64}$") }
    static func isDevice(_ s: String) -> Bool { matches(s, "^[0-9a-f]{16}$") }
    static func isMessageID(_ s: String) -> Bool { matches(s, "^[A-Za-z0-9_-]{1,64}$") }
    static func isBlobID(_ s: String) -> Bool { matches(s, "^[0-9a-f]{32}$") }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    /// Tên hiển thị server nhận: 1 đến 40 đơn vị UTF-16, không xuống dòng.
    static func cleanName(_ raw: String) -> String {
        var n = raw.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if n.isEmpty { n = "Mac" }
        while n.utf16.count > maxName { n.removeLast() }
        return n
    }

    /// Server `wss://host[/]` → địa chỉ WebSocket của team. nil nếu nhập sai.
    static func endpoint(server: String, team: String) -> URL? {
        let base = server.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard isTeamID(team), let url = URL(string: base + "/team/" + team),
              ["ws", "wss"].contains(url.scheme ?? ""), url.host != nil else { return nil }
        return url
    }

    /// wss → https, ws → http (tải file lên / xuống).
    static func httpBase(server: String) -> String {
        var base = server.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.hasPrefix("wss://") { base = "https://" + base.dropFirst(6) }
        else if base.hasPrefix("ws://") { base = "http://" + base.dropFirst(5) }
        return base
    }

    static func nowMS() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

// MARK: - Kiểu dữ liệu trên dây

/// Bản ghi thành viên, do admin (máy tạo team) ký. Admin tự ký bản ghi của mình.
struct TeamMember: Codable, Equatable, Identifiable {
    let device: String
    let name: String
    let sign: String
    let agree: String
    let by: String
    let ts: Int64
    let sig: String
    var id: String { device }

    var json: [String: Any] {
        ["device": device, "name": name, "sign": sign, "agree": agree, "by": by, "ts": ts, "sig": sig]
    }
}

/// Máy xin vào team, chờ admin duyệt.
struct TeamJoinRequest: Codable, Equatable, Identifiable {
    let device: String
    let name: String
    let sign: String
    let agree: String
    var id: String { device }
}

/// Admin gỡ một máy (có chữ ký).
struct TeamRemoval: Codable, Equatable {
    let device: String
    let ts: Int64
    let sig: String
}

/// Tin đã mã hoá: box = nội dung, keys = khoá tin bọc riêng cho từng máy nhận, sig = chữ ký người gửi.
struct TeamEnvelope: Codable, Equatable {
    let id: String
    let from: String
    let ts: Int64
    let box: String
    let keys: [String: String]
    let sig: String

    var json: [String: Any] { ["id": id, "from": from, "ts": ts, "box": box, "keys": keys, "sig": sig] }
}

/// Gói server gửi xuống.
enum TeamFrame: Equatable {
    case challenge(nonce: String)
    case welcome(device: String, root: String)
    case pending
    case members([TeamMember])
    case presence([String])
    case message(TeamEnvelope)
    case sent(id: String, delivered: [String], queued: [String])
    case uploadTicket(blob: String, token: String, rid: String?)
    case joinRequest(TeamJoinRequest)
    case joinClosed(device: String)
    case removed(TeamRemoval)
    case inviteOK(hash: String)
    case error(code: String, rid: String?)

    private struct Raw: Decodable {
        let v: Int?
        let type: String
        var nonce, device, root, id, blob, token, rid, hash, code, name, sign, agree: String?
        var members: [TeamMember]?
        var online, delivered, queued: [String]?
        var env: TeamEnvelope?
        var removal: TeamRemoval?
    }

    /// nil = gói lạ, hỏng hoặc khác phiên bản (bỏ qua, không đóng kết nối).
    static func parse(_ raw: String) -> TeamFrame? {
        guard raw != "pong", let f = try? JSONDecoder().decode(Raw.self, from: Data(raw.utf8)), f.v == 1 else { return nil }
        switch f.type {
        case "challenge": return f.nonce.map { .challenge(nonce: $0) }
        case "welcome":
            guard let d = f.device, let r = f.root else { return nil }
            return .welcome(device: d, root: r)
        case "pending": return .pending
        case "members": return f.members.map { .members($0) }
        case "presence": return .presence(f.online ?? [])
        case "msg": return f.env.map { .message($0) }
        case "sent":
            guard let id = f.id else { return nil }
            return .sent(id: id, delivered: f.delivered ?? [], queued: f.queued ?? [])
        case "upload.ticket":
            guard let b = f.blob, let t = f.token else { return nil }
            return .uploadTicket(blob: b, token: t, rid: f.rid)
        case "join.request":
            guard let d = f.device, let n = f.name, let s = f.sign, let a = f.agree else { return nil }
            return .joinRequest(TeamJoinRequest(device: d, name: n, sign: s, agree: a))
        case "join.closed": return f.device.map { .joinClosed(device: $0) }
        case "removed": return f.removal.map { .removed($0) }
        case "invite.ok": return f.hash.map { .inviteOK(hash: $0) }
        case "error": return .error(code: f.code ?? "?", rid: f.rid)
        default: return nil
        }
    }

    /// Gói gửi lên: JSON một dòng, luôn có "v": 1.
    static func encode(_ type: String, _ fields: [String: Any]) -> String? {
        var o = fields
        o["v"] = 1
        o["type"] = type
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Khoá của máy

/// Hai khoá riêng của máy này: Ed25519 để ký, X25519 để nhận khoá tin. Không rời máy.
struct TeamIdentity {
    let signKey: Curve25519.Signing.PrivateKey
    let agreeKey: Curve25519.KeyAgreement.PrivateKey

    static func generate() -> TeamIdentity { TeamIdentity(signKey: .init(), agreeKey: .init()) }

    /// Từ 32 byte khoá riêng mỗi loại (đọc từ Keychain, hoặc khoá cố định trong test).
    init?(signRaw: [UInt8], agreeRaw: [UInt8]) {
        guard let s = try? Curve25519.Signing.PrivateKey(rawRepresentation: signRaw),
              let a = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: agreeRaw) else { return nil }
        self.init(signKey: s, agreeKey: a)
    }

    init(signKey: Curve25519.Signing.PrivateKey, agreeKey: Curve25519.KeyAgreement.PrivateKey) {
        self.signKey = signKey
        self.agreeKey = agreeKey
    }

    var signPub: String { signKey.publicKey.rawRepresentation.base64EncodedString() }
    var agreePub: String { agreeKey.publicKey.rawRepresentation.base64EncodedString() }
    var device: String { TeamCrypto.deviceID(signPub: signPub) ?? "" }

    func sign(_ text: String) -> String {
        (try? signKey.signature(for: Data(text.utf8)))?.base64EncodedString() ?? ""
    }

    /// Lưu trong Keychain: một mục duy nhất (đọc một lần, macOS hỏi tối đa một lần).
    var stored: [String: String] {
        ["sign": signKey.rawRepresentation.base64EncodedString(), "agree": agreeKey.rawRepresentation.base64EncodedString()]
    }

    init?(stored: [String: String]) {
        guard let s = stored["sign"].flatMap({ Data(base64Encoded: $0) }),
              let a = stored["agree"].flatMap({ Data(base64Encoded: $0) }) else { return nil }
        self.init(signRaw: [UInt8](s), agreeRaw: [UInt8](a))
    }
}

enum TeamCryptoError: Error { case badKey, badSignature, notForMe, badBox }

// MARK: - Mật mã

enum TeamCrypto {
    /// Mã máy = 16 ký tự hex đầu của SHA-256(khoá ký công khai).
    static func deviceID(signPub: String) -> String? {
        guard let raw = Data(base64Encoded: signPub), raw.count == 32 else { return nil }
        return SHA256.hash(data: raw).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Vân tay để hai bên đọc cho nhau lúc duyệt: 8 ký tự đầu của mã máy, "ABCD 1234".
    static func fingerprint(_ device: String) -> String {
        let p = device.prefix(8).uppercased()
        return "\(p.prefix(4)) \(p.suffix(4))"
    }

    // Chuỗi được ký: các trường nối bằng "\n".

    static func helloText(team: String, nonce: String) -> String {
        [TeamWire.hello, team, nonce].joined(separator: "\n")
    }

    static func memberText(team: String, device: String, name: String, sign: String, agree: String, by: String, ts: Int64) -> String {
        [TeamWire.member, team, device, name, sign, agree, by, String(ts)].joined(separator: "\n")
    }

    static func memberText(team: String, _ m: TeamMember) -> String {
        memberText(team: team, device: m.device, name: m.name, sign: m.sign, agree: m.agree, by: m.by, ts: m.ts)
    }

    static func removalText(team: String, device: String, ts: Int64) -> String {
        [TeamWire.removal, team, device, String(ts)].joined(separator: "\n")
    }

    static func envelopeText(team: String, id: String, from: String, ts: Int64, box: String, keys: [String: String]) -> String {
        let k = keys.keys.sorted().map { "\($0):\(keys[$0]!)" }.joined(separator: ",")
        return [TeamWire.envelope, team, id, from, String(ts), box, k].joined(separator: "\n")
    }

    static func verify(signPub: String, text: String, sig: String) -> Bool {
        guard let raw = Data(base64Encoded: signPub), let s = Data(base64Encoded: sig),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(s, for: Data(text.utf8))
    }

    /// Bản ghi admin ký cho một máy (hoặc tự ký khi tạo team).
    static func memberRecord(team: String, device: String, name: String, sign: String, agree: String,
                             admin: TeamIdentity, ts: Int64 = TeamWire.nowMS()) -> TeamMember {
        let text = memberText(team: team, device: device, name: name, sign: sign, agree: agree, by: admin.device, ts: ts)
        return TeamMember(device: device, name: name, sign: sign, agree: agree, by: admin.device, ts: ts, sig: admin.sign(text))
    }

    static func removal(team: String, device: String, admin: TeamIdentity, ts: Int64 = TeamWire.nowMS()) -> TeamRemoval {
        TeamRemoval(device: device, ts: ts, sig: admin.sign(removalText(team: team, device: device, ts: ts)))
    }

    /// Chỉ giữ thành viên có chữ ký hợp lệ của admin đã ghim (`root`): server không chèn được khoá lạ để đọc tin.
    /// Bản ghi cũ hơn lần bị gỡ (`revoked`) bị bỏ; được duyệt lại (bản ghi mới hơn) thì nhận.
    static func verifiedMembers(_ list: [TeamMember], team: String, root: String, revoked: [String: Int64]) -> [TeamMember] {
        guard let r = list.first(where: { $0.device == root }), r.by == root,
              deviceID(signPub: r.sign) == root,
              verify(signPub: r.sign, text: memberText(team: team, r), sig: r.sig) else { return [] }
        return list.filter { m in
            guard m.ts > (revoked[m.device] ?? -1), m.by == root, deviceID(signPub: m.sign) == m.device,
                  !m.name.isEmpty, m.name.utf16.count <= TeamWire.maxName, !m.name.contains("\n") else { return false }
            return m.device == root || verify(signPub: r.sign, text: memberText(team: team, m), sig: m.sig)
        }
    }

    // MARK: Tin nhắn

    private static func wrapKey(me: TeamIdentity, peerAgree: String, team: String, id: String, from: String, to: String) throws -> SymmetricKey {
        guard let raw = Data(base64Encoded: peerAgree),
              let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else { throw TeamCryptoError.badKey }
        let secret = try me.agreeKey.sharedSecretFromKeyAgreement(with: pub)
        let info = Data([TeamWire.wrap, team, from, to].joined(separator: "\n").utf8)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(id.utf8), sharedInfo: info, outputByteCount: 32)
    }

    private static func bodyAAD(team: String, id: String, from: String) -> Data {
        Data([TeamWire.body, team, id, from].joined(separator: "\n").utf8)
    }

    /// Mã hoá nội dung một lần, bọc khoá tin riêng cho từng người nhận, ký cả phong bì.
    static func seal(_ plain: [UInt8], team: String, id: String, me: TeamIdentity, to recipients: [TeamMember],
                     ts: Int64 = TeamWire.nowMS()) throws -> TeamEnvelope {
        let msgKey = SymmetricKey(size: .bits256)
        let from = me.device
        let box = try ChaChaPoly.seal(Data(plain), using: msgKey, authenticating: bodyAAD(team: team, id: id, from: from)).combined
        let rawKey = msgKey.withUnsafeBytes { Data($0) }
        var keys: [String: String] = [:]
        for r in recipients {
            let k = try wrapKey(me: me, peerAgree: r.agree, team: team, id: id, from: from, to: r.device)
            keys[r.device] = try ChaChaPoly.seal(rawKey, using: k).combined.base64EncodedString()
        }
        let boxB64 = box.base64EncodedString()
        let sig = me.sign(envelopeText(team: team, id: id, from: from, ts: ts, box: boxB64, keys: keys))
        return TeamEnvelope(id: id, from: from, ts: ts, box: boxB64, keys: keys, sig: sig)
    }

    /// Kiểm chữ ký người gửi, mở khoá tin của mình, giải mã nội dung.
    static func open(_ env: TeamEnvelope, team: String, me: TeamIdentity, sender: TeamMember) throws -> [UInt8] {
        guard env.from == sender.device else { throw TeamCryptoError.badBox }
        let text = envelopeText(team: team, id: env.id, from: env.from, ts: env.ts, box: env.box, keys: env.keys)
        guard verify(signPub: sender.sign, text: text, sig: env.sig) else { throw TeamCryptoError.badSignature }
        guard let wrapped = env.keys[me.device].flatMap({ Data(base64Encoded: $0) }) else { throw TeamCryptoError.notForMe }
        let k = try wrapKey(me: me, peerAgree: sender.agree, team: team, id: env.id, from: env.from, to: me.device)
        let rawKey = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: wrapped), using: k)
        guard let boxData = Data(base64Encoded: env.box) else { throw TeamCryptoError.badBox }
        let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: boxData), using: SymmetricKey(data: rawKey),
                                        authenticating: bodyAAD(team: team, id: env.id, from: env.from))
        return [UInt8](plain)
    }

    // MARK: File

    /// File mã hoá bằng khoá riêng (32 byte, gửi trong tin đã mã hoá). Không AAD.
    static func sealFile(_ data: Data) throws -> (sealed: Data, key: String) {
        let key = SymmetricKey(size: .bits256)
        let sealed = try ChaChaPoly.seal(data, using: key).combined
        return (sealed, key.withUnsafeBytes { Data($0) }.base64EncodedString())
    }

    static func openFile(_ sealed: Data, key: String) throws -> Data {
        guard let k = Data(base64Encoded: key), k.count == 32 else { throw TeamCryptoError.badKey }
        return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: SymmetricKey(data: k))
    }

    /// Chuỗi hex ngẫu nhiên (mã tin, bí mật mã mời).
    static func randomHex(_ bytes: Int) -> String {
        SymmetricKey(size: SymmetricKeySize(bitCount: bytes * 8)).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Nội dung tin (sau khi giải mã)

enum TeamBody: Equatable {
    /// direct: true = tin riêng, false = cả team, nil = máy gửi bản cũ không có cờ này.
    case text(String, knock: Bool, direct: Bool?)
    case file(name: String, size: Int, blob: String, key: String, direct: Bool?)
    /// Admin chia sẻ tin cũ của "Cả team" cho máy vừa được duyệt.
    case history([TeamSharedMessage])

    static func parse(_ plain: [UInt8]) -> TeamBody? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any] else { return nil }
        let direct = o["direct"] as? Bool
        if o["history"] != nil {
            return TeamSharedMessage.parse(plain).map { .history($0) }
        }
        if let f = o["file"] as? [String: Any] {
            guard let name = f["name"] as? String, let blob = f["blob"] as? String, TeamWire.isBlobID(blob),
                  let key = f["key"] as? String, Data(base64Encoded: key)?.count == 32 else { return nil }
            return .file(name: name, size: (f["size"] as? NSNumber)?.intValue ?? 0, blob: blob, key: key, direct: direct)
        }
        guard let text = o["text"] as? String else { return nil }
        return .text(text, knock: o["knock"] as? Bool == true, direct: direct)
    }

    /// JSON để mã hoá. Luôn ghi cờ "direct" (máy nhận dựa vào nó để biết tin riêng hay cả team).
    static func encode(text: String, knock: Bool = false, direct: Bool) -> [UInt8] {
        var o: [String: Any] = ["text": text, "direct": direct]
        if knock { o["knock"] = true }
        return json(o)
    }

    static func encode(file name: String, size: Int, blob: String, key: String, direct: Bool) -> [UInt8] {
        json(["file": ["name": name, "size": size, "blob": blob, "key": key], "direct": direct])
    }

    private static func json(_ o: [String: Any]) -> [UInt8] {
        [UInt8]((try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data())
    }

    /// Tin riêng hay cả team. Máy gửi bản cũ không ghi cờ: gõ cửa, hoặc team từ ba máy mà chỉ một người nhận, là tin riêng.
    static func isDirect(flag: Bool?, knock: Bool, recipients: Int, teamSize: Int) -> Bool {
        if let flag { return flag && recipients == 1 }
        return recipients == 1 && (knock || teamSize > 2)
    }

    /// Tên file nhận được: bỏ đường dẫn và ký tự lạ, không để trống, không bắt đầu bằng dấu chấm.
    static func safeFileName(_ raw: String) -> String {
        let name = String(raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines)).prefix(200))
        return name.isEmpty ? "file" : name
    }
}

/// Bản sao một tin chữ trong "Cả team" do admin gửi cho máy mới. `date` là giây kể từ 2001 (cách JSONEncoder
/// mặc định ghi Date).
struct TeamSharedMessage: Codable, Equatable {
    let id: String
    let from: String
    let name: String
    let text: String
    let date: Date

    static let maxCount = 100
    static let maxBytes = 32_000

    private struct Share: Decodable { let history: [TeamSharedMessage] }

    static func parse(_ plain: [UInt8]) -> [TeamSharedMessage]? {
        guard plain.count <= maxBytes, let s = try? JSONDecoder().decode(Share.self, from: Data(plain)),
              s.history.count <= maxCount else { return nil }
        return s.history.filter {
            TeamWire.isMessageID($0.id) && TeamWire.isDevice($0.from)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var secondsSince1970: Double { date.timeIntervalSince1970 }
}

// MARK: - Mã mời

/// Một chuỗi để dán: server, team, bí mật (24 giờ), mã máy admin để ghim.
struct TeamInvite: Codable, Equatable {
    let s: String
    let t: String
    let k: String
    let r: String

    var code: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return TeamWire.invitePrefix + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func parse(_ raw: String) -> TeamInvite? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix(TeamWire.invitePrefix) else { return nil }
        s = String(s.dropFirst(TeamWire.invitePrefix.count))
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s), let inv = try? JSONDecoder().decode(TeamInvite.self, from: data),
              TeamWire.isTeamID(inv.t), TeamWire.matches(inv.k, "^[0-9a-f]{32}$"), TeamWire.isDevice(inv.r),
              TeamWire.endpoint(server: inv.s, team: inv.t) != nil else { return nil }
        return inv
    }

    static func newSecret() -> String { TeamCrypto.randomHex(16) }
    static func hash(_ secret: String) -> String { TeamCrypto.sha256Hex(secret) }
}
