import Testing
@testable import zMac

// TeamLink v1: chuỗi ký, phong bì mã hoá, kiểm chữ ký thành viên, mã mời, đọc gói server.
// Vector "node" do Node crypto tạo theo mô tả giao thức (khoá cố định), để chắc zMac nói chuyện được với máy khác.
// Không import Foundation (xem NowPlayingAdapterTests).

private let team = "dev-team"
private let nodeA = (sign: "iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w=", agree: "zo060cy2M+x7cMF4FKXHbs0CloUFDTRHRboFhw5YfVk=",
                     device: "34750f98bd59fcfc")
private let nodeMembers = """
{"v":1,"type":"members","members":[
 {"device":"34750f98bd59fcfc","name":"Lan","sign":"iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w=",\
"agree":"zo060cy2M+x7cMF4FKXHbs0CloUFDTRHRboFhw5YfVk=","by":"34750f98bd59fcfc","ts":1795000000001,\
"sig":"0ZYbCD8pCZ8bzU63FPACDtB4k03EZErnSV3OJAX8v4oJKmlZGfSAOKyw275Z/yvoUeUj+L0ntjJhHWgxTrzABA=="},
 {"device":"b62e867fa2f33afe","name":"Minh","sign":"7UkoxijRwsbq6QM4kFmVYSlZJzpcY/k2NsFGFKyHN9E=",\
"agree":"rAGyIJ6GNU+4UyN7XeD0+rE8f8v0M6YcAZNpYX/s8Qs=","by":"34750f98bd59fcfc","ts":1795000000002,\
"sig":"YLcO38jwgmpFRGO/4wVsyB7baHqgbzBdxrgg/bPCmMAN/u6+zTcyGeG2k7mAr1cYpoFWt2BqxgwUFUdI6MY/Bg=="}]}
"""
private let nodeEnvelope = """
{"v":1,"type":"msg","env":{"id":"a1b2c3d4e5f6","from":"34750f98bd59fcfc","ts":1795000000000,\
"box":"ZmZmZmZmZmZmZmZmjqYQUJxG7GHnK+T5L5I8qS4xwo9oRF+DMNig66LGhc0RVSZoXoHA58kqLF6CYVVx0Yzsyr1mQMgnI3KYjQ==",\
"keys":{"b62e867fa2f33afe":"d3d3d3d3d3d3d3d3CvEugzg2jlPB9/eORpXFKkj79TUoldDPeQsqudLm93TsCtScS1Zbp8em1N97zGzH"},\
"sig":"kJ6hfW9yqbSjDesfGvyVsk9mm+q948vN83AJPE7brxFHii2UAEL0x9G5iX8PXV7VpC3CUUhwNodObNGPQZt+Bg=="}}
"""
private let nodeInvite = "roost-team:eyJzIjoid3NzOi8vcmVsYXkuZXhhbXBsZS53b3JrZXJzLmRldiIsInQiOiJkZXYtdGVhbSIsImsiOiIwMTIzNDU2Nzg5YWJjZGVmMDEyMzQ1Njc4OWFiY2RlZiIsInIiOiIzNDc1MGY5OGJkNTlmY2ZjIn0"

/// Máy B của vector: khoá ký 32 byte 0x03, khoá trao đổi 32 byte 0x04.
private func nodeB() -> TeamIdentity? {
    TeamIdentity(signRaw: [UInt8](repeating: 3, count: 32), agreeRaw: [UInt8](repeating: 4, count: 32))
}

private func members(_ raw: String) -> [TeamMember] {
    if case .members(let list)? = TeamFrame.parse(raw) { return list }
    return []
}

@Test func deviceIDAndKeysMatchNode() throws {
    let b = try #require(nodeB())
    #expect(b.signPub == "7UkoxijRwsbq6QM4kFmVYSlZJzpcY/k2NsFGFKyHN9E=")
    #expect(b.agreePub == "rAGyIJ6GNU+4UyN7XeD0+rE8f8v0M6YcAZNpYX/s8Qs=")
    #expect(b.device == "b62e867fa2f33afe")
    #expect(TeamCrypto.deviceID(signPub: nodeA.sign) == nodeA.device)
    #expect(TeamCrypto.fingerprint(nodeA.device) == "3475 0F98")
}

@Test func opensEnvelopeSealedByNode() throws {
    let b = try #require(nodeB())
    let list = TeamCrypto.verifiedMembers(members(nodeMembers), team: team, root: nodeA.device, revoked: [:])
    #expect(list.map(\.name) == ["Lan", "Minh"])
    guard case .message(let env)? = TeamFrame.parse(nodeEnvelope) else { Issue.record("không đọc được gói msg"); return }
    let sender = try #require(list.first { $0.device == env.from })
    let plain = try TeamCrypto.open(env, team: team, me: b, sender: sender)
    #expect(TeamBody.parse(plain) == .text("Chào từ Node 👋", knock: false, direct: true))
    // Sai team (chuỗi ký khác) thì không mở được.
    #expect(throws: (any Error).self) { try TeamCrypto.open(env, team: "other-team", me: b, sender: sender) }
}

@Test func sealedEnvelopeOpensForEachRecipientOnly() throws {
    let a = TeamIdentity.generate(), b = TeamIdentity.generate(), c = TeamIdentity.generate()
    let rec = { (x: TeamIdentity, name: String) in
        TeamCrypto.memberRecord(team: team, device: x.device, name: name, sign: x.signPub, agree: x.agreePub, admin: a)
    }
    let ma = rec(a, "A"), mb = rec(b, "B"), mc = rec(c, "C")
    let body = TeamBody.encode(text: "Ra họp 5 phút không?", knock: true, direct: true)
    let env = try TeamCrypto.seal(body, team: team, id: "abc123", me: a, to: [mb])
    #expect(env.keys.keys.sorted() == [b.device])
    #expect(TeamBody.parse(try TeamCrypto.open(env, team: team, me: b, sender: ma)) == .text("Ra họp 5 phút không?", knock: true, direct: true))
    // Không phải người nhận.
    #expect(throws: (any Error).self) { try TeamCrypto.open(env, team: team, me: c, sender: ma) }
    // Mạo danh người gửi khác.
    #expect(throws: (any Error).self) { try TeamCrypto.open(env, team: team, me: b, sender: mc) }
    // Sửa thời điểm (server đổi phong bì) thì chữ ký sai.
    let forged = TeamEnvelope(id: env.id, from: env.from, ts: env.ts + 1, box: env.box, keys: env.keys, sig: env.sig)
    #expect(throws: (any Error).self) { try TeamCrypto.open(forged, team: team, me: b, sender: ma) }
}

@Test func membersMustBeSignedByPinnedAdmin() {
    let admin = TeamIdentity.generate(), bob = TeamIdentity.generate(), mallory = TeamIdentity.generate()
    let root = TeamCrypto.memberRecord(team: team, device: admin.device, name: "Admin", sign: admin.signPub,
                                       agree: admin.agreePub, admin: admin, ts: 10)
    let b = TeamCrypto.memberRecord(team: team, device: bob.device, name: "Bob", sign: bob.signPub, agree: bob.agreePub,
                                    admin: admin, ts: 20)
    // Server chèn một máy tự ký: bị bỏ.
    let m = TeamCrypto.memberRecord(team: team, device: mallory.device, name: "Mallory", sign: mallory.signPub,
                                    agree: mallory.agreePub, admin: mallory, ts: 30)
    // Server đổi khoá trao đổi của Bob (để đọc tin gửi Bob): chữ ký admin không còn khớp.
    let swapped = TeamMember(device: b.device, name: b.name, sign: b.sign, agree: mallory.agreePub, by: b.by, ts: b.ts, sig: b.sig)
    let all = [root, b, m]
    #expect(TeamCrypto.verifiedMembers(all, team: team, root: admin.device, revoked: [:]).map(\.name) == ["Admin", "Bob"])
    #expect(TeamCrypto.verifiedMembers([root, swapped], team: team, root: admin.device, revoked: [:]).map(\.name) == ["Admin"])
    // Ghim admin khác (mã mời của team khác): không tin ai.
    #expect(TeamCrypto.verifiedMembers(all, team: team, root: bob.device, revoked: [:]).isEmpty)
    // Bị gỡ lúc 25: bản ghi lúc 20 bị bỏ; được duyệt lại (bản ghi mới hơn) thì nhận.
    #expect(TeamCrypto.verifiedMembers(all, team: team, root: admin.device, revoked: [bob.device: 25]).map(\.name) == ["Admin"])
    let again = TeamCrypto.memberRecord(team: team, device: bob.device, name: "Bob", sign: bob.signPub, agree: bob.agreePub,
                                        admin: admin, ts: 40)
    #expect(TeamCrypto.verifiedMembers([root, again], team: team, root: admin.device, revoked: [bob.device: 25]).count == 2)
}

@Test func removalSignedByAdminVerifies() {
    let admin = TeamIdentity.generate()
    let r = TeamCrypto.removal(team: team, device: "0123456789abcdef", admin: admin, ts: 99)
    #expect(TeamCrypto.verify(signPub: admin.signPub, text: TeamCrypto.removalText(team: team, device: r.device, ts: r.ts), sig: r.sig))
    #expect(!TeamCrypto.verify(signPub: admin.signPub, text: TeamCrypto.removalText(team: team, device: r.device, ts: 100), sig: r.sig))
}

@Test func signedTextsMatchProtocol() {
    #expect(TeamCrypto.helloText(team: "t1x", nonce: "n") == "roost-hello-v1\nt1x\nn")
    #expect(TeamCrypto.envelopeText(team: "t1x", id: "i", from: "f", ts: 5, box: "b", keys: ["bb": "2", "aa": "1"])
            == "roost-msg-v1\nt1x\ni\nf\n5\nb\naa:1,bb:2")
    #expect(TeamCrypto.removalText(team: "t1x", device: "d", ts: 7) == "roost-remove-v1\nt1x\nd\n7")
}

@Test func inviteCodes() throws {
    let inv = try #require(TeamInvite.parse(nodeInvite))
    #expect(inv.s == "wss://relay.example.workers.dev")
    #expect(inv.t == team)
    #expect(inv.r == nodeA.device)
    #expect(TeamInvite.parse("  " + nodeInvite + "\n") == inv)
    // Mã zMac tạo đọc lại được, và bắt đầu bằng tiền tố chung.
    let mine = TeamInvite(s: "ws://localhost:8787", t: "abc", k: TeamInvite.newSecret(), r: "0123456789abcdef")
    #expect(mine.code.hasPrefix("roost-team:"))
    #expect(TeamInvite.parse(mine.code) == mine)
    #expect(TeamInvite.parse("zmac-team:" + nodeInvite.dropFirst(11)) == nil)
    #expect(TeamInvite.parse(TeamInvite(s: "https://x.dev", t: "abc", k: mine.k, r: mine.r).code) == nil)
    #expect(TeamInvite.parse(TeamInvite(s: "wss://x.dev", t: "ABC", k: mine.k, r: mine.r).code) == nil)
    #expect(TeamInvite.hash("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}

@Test func parsesServerFrames() {
    #expect(TeamFrame.parse(#"{"v":1,"type":"challenge","nonce":"n-1"}"#) == .challenge(nonce: "n-1"))
    #expect(TeamFrame.parse(#"{"v":1,"type":"welcome","device":"a","root":"b"}"#) == .welcome(device: "a", root: "b"))
    #expect(TeamFrame.parse(#"{"v":1,"type":"presence","online":["a","b"]}"#) == .presence(["a", "b"]))
    #expect(TeamFrame.parse(#"{"v":1,"type":"sent","id":"x","delivered":["a"],"queued":[]}"#)
            == .sent(id: "x", delivered: ["a"], queued: []))
    #expect(TeamFrame.parse(#"{"v":1,"type":"error","code":"quota_team","rid":"r1"}"#) == .error(code: "quota_team", rid: "r1"))
    #expect(TeamFrame.parse(#"{"v":1,"type":"upload.ticket","blob":"b","token":"t","size":3,"rid":"r"}"#)
            == .uploadTicket(blob: "b", token: "t", rid: "r"))
    #expect(TeamFrame.parse(#"{"v":2,"type":"pending"}"#) == nil)
    #expect(TeamFrame.parse(#"{"v":1,"type":"mystery"}"#) == nil)
    #expect(TeamFrame.parse("pong") == nil)
    #expect(TeamFrame.parse("không phải JSON") == nil)
    #expect(members(nodeMembers).count == 2)
}

@Test func directFlagAndOldClients() {
    #expect(TeamBody.isDirect(flag: true, knock: false, recipients: 1, teamSize: 2))
    #expect(!TeamBody.isDirect(flag: false, knock: false, recipients: 1, teamSize: 2))
    // Cờ direct nhưng gửi cho nhiều người: coi như cả team.
    #expect(!TeamBody.isDirect(flag: true, knock: false, recipients: 3, teamSize: 4))
    // Máy cũ không có cờ: team hai máy thì chỉ gõ cửa là tin riêng, team từ ba máy thì một người nhận là tin riêng.
    #expect(!TeamBody.isDirect(flag: nil, knock: false, recipients: 1, teamSize: 2))
    #expect(TeamBody.isDirect(flag: nil, knock: true, recipients: 1, teamSize: 2))
    #expect(TeamBody.isDirect(flag: nil, knock: false, recipients: 1, teamSize: 3))
}

@Test func bodiesRoundTrip() {
    #expect(TeamBody.parse(TeamBody.encode(text: "hi", direct: false)) == .text("hi", knock: false, direct: false))
    let key = "VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVU="
    #expect(TeamBody.parse(TeamBody.encode(file: "a.pdf", size: 9, blob: String(repeating: "a", count: 32), key: key, direct: true))
            == .file(name: "a.pdf", size: 9, blob: String(repeating: "a", count: 32), key: key, direct: true))
    // Mã file lạ (có thể là đường dẫn) thì bỏ.
    #expect(TeamBody.parse(Array(#"{"file":{"name":"a","size":1,"blob":"../x","key":"VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVU="}}"#.utf8)) == nil)
    #expect(TeamBody.parse(Array(#"{"knock":true}"#.utf8)) == nil)
}

@Test func sharedHistoryUsesReferenceDate() throws {
    // JSONEncoder mặc định ghi Date là số giây kể từ 2001-01-01.
    let json = #"{"history":[{"id":"m1","from":"0123456789abcdef","name":"Lan","text":"Chào cả team","date":800000000},"# +
        #"{"id":"bad id!","from":"0123456789abcdef","name":"X","text":"y","date":1}]}"#
    guard case .history(let rows)? = TeamBody.parse(Array(json.utf8)) else { Issue.record("không đọc được"); return }
    #expect(rows.count == 1)
    let r = try #require(rows.first)
    #expect(r.text == "Chào cả team")
    #expect(r.secondsSince1970 == 800000000 + 978307200)
}

@Test func safeNames() {
    #expect(TeamBody.safeFileName("../../.ssh/id_rsa") == "-..-.ssh-id_rsa")
    #expect(TeamBody.safeFileName("...") == "file")
    #expect(TeamBody.safeFileName("báo cáo.pdf") == "báo cáo.pdf")
    #expect(TeamWire.cleanName("  Máy\nmới  ") == "Máy mới")
    #expect(TeamWire.cleanName(String(repeating: "ả", count: 60)).utf16.count == 40)
    #expect(TeamWire.cleanName("") == "Mac")
    #expect(TeamWire.endpoint(server: "wss://x.workers.dev/", team: "my-team")?.absoluteString == "wss://x.workers.dev/team/my-team")
    #expect(TeamWire.endpoint(server: "https://x.workers.dev", team: "my-team") == nil)
    #expect(TeamWire.httpBase(server: "wss://x.workers.dev") == "https://x.workers.dev")
}
