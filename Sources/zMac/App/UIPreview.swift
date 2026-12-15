#if DEBUG
import AppKit
import SwiftUI
import ZMacShared

/// Chỉ có trong bản debug: `zMac --render-ui THƯ_MỤC` vẽ các màn hình chính ra PNG mà không mở cửa sổ nào,
/// để xem giao diện khi sửa mà không phải chạy app. Module được tạo nhưng không start().
@MainActor
enum UIPreview {
    /// Đang vẽ xem trước: Pref.set bỏ qua, không ghi defaults.
    nonisolated(unsafe) static var active = false

    static func run(to dir: String) {
        active = true
        // --vi / --en: chụp giao diện theo ngôn ngữ đó (mặc định theo máy).
        if CommandLine.arguments.contains("--vi") { LangState.shared.previewSet(vietnamese: true) }
        if CommandLine.arguments.contains("--en") { LangState.shared.previewSet(vietnamese: false) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let manager = ModuleManager.shared
        manager.attachForPreview()
        manager.module(ClaudeModule.self)?.previewUsage()
        manager.module(CalendarModule.self)?.previewSample()
        manager.module(DevicesModule.self)?.previewSample()
        manager.module(TeamModule.self)?.previewSample()
        manager.module(AudioModule.self)?.previewVolume(0.62)

        for sel in ["general", "performance"] + manager.types.map({ $0.id }) + ["about"] {
            save("settings-\(sel)", SettingsRoot(selection: sel), CGSize(width: 860, height: 620), to: out)
        }
        save("popover", QuickPanel(), nil, to: out)
        if let team = manager.module(TeamModule.self) {
            team.previewSample(joined: false)
            save("settings-team-new", SettingsRoot(selection: TeamModule.id), CGSize(width: 860, height: 620), to: out)
            team.previewSample()
        }

        // Đổi ngôn ngữ phải vẽ lại ngay trên chính cửa sổ đang mở.
        let lang = LangState.shared.isVietnamese
        let host = NSHostingView(rootView: AnyView(SettingsRoot(selection: "general").environment(\.colorScheme, .dark)))
        snapshot(host, CGSize(width: 860, height: 300), to: out.appendingPathComponent("lang-before.png"))
        LangState.shared.previewSet(vietnamese: !lang)
        snapshot(host, CGSize(width: 860, height: 300), to: out.appendingPathComponent("lang-after.png"))
        LangState.shared.previewSet(vietnamese: lang)

        if let notch = manager.module(NotchModule.self) {
            // Lời tự hiện dưới trình phát khi bật: ảnh chính có lời mẫu.
            notch.lyricsEnabled = true
            notch.lyrics.previewSet(.found(.synced(sampleLyrics)), for: sampleTrack)
            notch.preview(open: true, track: sampleTrack, hud: nil)
            let size = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
            notch.preview(open: true, track: sampleTrack, hud: nil)
            save("notch-open", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            // Video trình duyệt / livestream: không có thời lượng, sóng chạy cả thanh, không có nút kéo.
            var stream = sampleTrack
            stream.duration = nil
            stream.position = nil
            stream.bundleID = "com.brave.Browser"
            stream.title = "Restream hôm qua"
            stream.artist = "MixiGaming"
            notch.preview(open: true, track: stream, hud: nil)
            save("notch-open-stream", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: true, track: sampleTrack, hud: nil)

            // Ảnh đầu README: notch đang mở và HUD ⌥⇥ trên cùng một nền.
            let hud = SwitcherState()
            hud.items = sampleWindows
            hud.selected = 1
            hud.columns = hud.items.count
            save("readme-hero", ZStack(alignment: .top) {
                ZBackdrop()
                VStack(spacing: 70) {
                    NotchRootView(model: notch.previewSurface).frame(height: notch.previewSurface.expandedSize.height)
                    SwitcherView(state: hud, onSelect: { _ in })
                }
            }, CGSize(width: 1180, height: 410), to: out)
            if let claude = manager.module(ClaudeModule.self) {
                claude.previewRequests()
                save("notch-claude", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
                // Câu hỏi / kế hoạch làm notch cao thêm: dựng lại hình và khung ảnh theo kích thước mới.
                claude.previewQuestion()
                notch.preview(open: true, track: sampleTrack, hud: nil)
                let tall = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
                save("notch-claude-question", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, tall, to: out)
                claude.previewPlan()
                notch.preview(open: true, track: sampleTrack, hud: nil)
                save("notch-claude-plan", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, tall, to: out)
                claude.clearPreview()
            }
            // Lời dưới trình phát: chưa bật (hỏi bật), không tìm thấy, có lời.
            notch.preview(open: true, track: sampleTrack, hud: nil)
            let lyricsSize = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
            notch.lyricsEnabled = false
            save("notch-lyrics-off", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, lyricsSize, to: out)
            notch.lyricsEnabled = true
            notch.lyrics.previewSet(.notFound, for: sampleTrack)
            save("notch-lyrics-notfound", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, lyricsSize, to: out)
            notch.lyrics.previewSet(.found(.synced(sampleLyrics)), for: sampleTrack)
            save("notch-lyrics", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, lyricsSize, to: out)
            // Trình phát trên màn hình khoá (đang bật lời), trên nền giả màn hình khoá.
            for style in [LockScreenStyle.compact, .full] {
                notch.lockScreenStyle = style
                save("lockscreen-\(style.rawValue)", lockBackdrop(LockScreenWidgetView(model: notch)),
                     CGSize(width: 720, height: 470), to: out)
            }
            notch.lockScreenStyle = .compact
            save("settings-lockscreen", ZStack { ZBackdrop(); Form { notch.lockScreenSettings }.formStyle(.grouped)
                    .scrollContentBackground(.hidden).zCompactForm() },
                 CGSize(width: 660, height: 360), to: out)
            notch.lockScreenStyle = .off
            if manager.module(TeamModule.self) != nil {
                notch.tab = .team   // trước preview(): kích thước khung tính lúc gọi preview()
                notch.preview(open: true, track: sampleTrack, hud: nil)
                let teamSize = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
                save("notch-team", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, teamSize, to: out)
                notch.tab = .nowPlaying
                notch.preview(open: false, track: nil, hud: nil,
                              alert: NotchAlert(symbol: "hand.wave.fill", tint: Color(hex: 0xFFD60A), title: L("Minh gõ cửa", "Minh is knocking"),
                                                value: "", detail: "Ra họp 5 phút không?", opensTeam: true))
                save("notch-team-alert", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            }
            // Tab Điều khiển và trang chọn loa (số liệu mẫu, không đọc máy thật).
            notch.controls.previewSample()
            notch.previewBattery(BatterySnapshot(percent: 84, isCharging: false, externalConnected: false, fullyCharged: false,
                                                 temperature: 30, cycleCount: 120, designCapacity: 4500, maxCapacity: 4400,
                                                 adapterWatts: 0, timeRemaining: 312))
            notch.tab = .controls
            notch.preview(open: true, track: sampleTrack, hud: nil)
            let controlsSize = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
            save("notch-controls", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, controlsSize, to: out)
            notch.controls.go(.outputs)
            save("notch-controls-outputs", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, controlsSize, to: out)
            notch.controls.go(.wifi)
            save("notch-controls-wifi", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, controlsSize, to: out)
            notch.controls.wifiPage?.previewPassword()
            save("notch-controls-wifi-password", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, controlsSize, to: out)
            notch.controls.go(.bluetooth)
            save("notch-controls-bluetooth", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, controlsSize, to: out)
            notch.controls.go(.main)
            // Bề rộng hẹp nhất (680, không có chip pin thiết bị): tab chật nhất vẫn phải vừa.
            if let dev = manager.module(DevicesModule.self) {
                let shown = dev.showInNotch
                dev.showInNotch = false
                notch.preview(open: true, track: sampleTrack, hud: nil)
                let narrow = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
                save("notch-controls-narrow", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, narrow, to: out)
                dev.showInNotch = shown
                notch.preview(open: true, track: sampleTrack, hud: nil)
            }
            // Tab Hệ thống (số liệu mẫu).
            notch.activity.previewSample()
            notch.tab = .activity
            notch.preview(open: true, track: sampleTrack, hud: nil)
            let activitySize = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
            save("notch-activity", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, activitySize, to: out)
            // Tab Lịch: đang gõ câu thêm nhanh; rồi dòng báo vừa xong kèm Hoàn tác.
            if let cal = manager.module(CalendarModule.self) {
                notch.tab = .calendar
                notch.preview(open: true, track: sampleTrack, hud: nil)
                let calSize = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
                cal.quickKind = .event
                cal.previewQuickText = "họp team 15:30 mai"
                save("notch-calendar-typing", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, calSize, to: out)
                cal.quickKind = .reminder
                cal.previewQuickText = ""
                cal.previewNote(CalendarNote(text: L("Đã xong “Gửi hợp đồng cho anh Nam”", "Done: “Send the contract to Nam”"), ok: true, undoReminder: "r0"))
                save("notch-calendar", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, calSize, to: out)
                if let dev = manager.module(DevicesModule.self) {
                    let shown = dev.showInNotch
                    dev.showInNotch = false
                    notch.preview(open: true, track: sampleTrack, hud: nil)
                    let narrow = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
                    save("notch-calendar-narrow", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, narrow, to: out)
                    dev.showInNotch = shown
                    notch.preview(open: true, track: sampleTrack, hud: nil)
                }
                cal.previewNote(nil)
            }
            notch.previewBattery(nil)
            notch.tab = .pet
            notch.preview(open: true, track: sampleTrack, hud: nil)
            save("notch-pet", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.tab = .nowPlaying
            notch.preview(open: false, track: nil, hud: nil)
            save("notch-pet-wing", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: sampleTrack, hud: nil)
            save("notch-live-pet", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: sampleTrack, hud: nil)
            save("notch-live", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: sampleTrack, hud: NotchHUD(symbol: "bolt.fill", text: "82%", color: ZTheme.green.light))
            save("notch-charging", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: sampleTrack,
                          hud: NotchHUD(symbol: "speaker.wave.2.fill", text: "63%", color: .white, level: 0.625))
            save("notch-volume", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: sampleTrack,
                          hud: NotchHUD(symbol: "tv", text: "Chỉnh trên TV", color: .white.opacity(0.85), wide: true))
            // Đúng notch MacBook Air M4 (209 × 38): số "100%" không được bị cắt.
            notch.preview(open: false, track: nil, hud: NotchHUD(symbol: "speaker.wave.3.fill", text: "100%", color: .white, level: 1),
                          notch: CGSize(width: 209, height: 38))
            save("notch-volume-100", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.wingsBothSides = false
            notch.preview(open: false, track: nil, hud: NotchHUD(symbol: "speaker.wave.3.fill", text: "100%", color: .white, level: 1),
                          notch: CGSize(width: 209, height: 38))
            save("notch-volume-100-left", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.wingsBothSides = true
            // Tắt tiếng khi loa đang 100%: thanh rỗng, số 0%.
            notch.preview(open: false, track: nil,
                          hud: NotchHUD(symbol: MediaKeyEvent.volumeSymbol(1, muted: true),
                                        text: MediaKeyEvent.volumeText(1, muted: true), color: .white, level: 0),
                          notch: CGSize(width: 209, height: 38))
            save("notch-volume-muted", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: sampleTrack,
                          hud: NotchHUD(symbol: "tv", text: "Chỉnh trên TV", color: .white.opacity(0.85), wide: true))
            save("notch-volume-fixed", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: nil, hud: NotchHUD(symbol: "sun.max.fill", text: "81%", color: .white, level: 0.8125))
            save("notch-brightness", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.wingsBothSides = false
            notch.preview(open: false, track: nil, hud: NotchHUD(symbol: "sun.max.fill", text: "81%", color: .white, level: 0.8125))
            save("notch-brightness-left", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.wingsBothSides = true
            notch.preview(open: false, track: nil, hud: nil, alert: LowBattery.alert(percent: 10, lowPower: false))
            save("notch-lowbattery", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            // Pin thiết bị: AirPods vừa kết nối, chuột Logitech sắp hết pin.
            notch.preview(open: false, track: nil,
                          hud: NotchHUD(symbol: DeviceBattery.symbol(kind: .headphones, name: "AirPods Pro"), text: "75%",
                                        color: .white, level: 0.75))
            save("notch-device-hud", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)
            notch.preview(open: false, track: nil, hud: nil,
                          alert: NotchAlert(symbol: "computermouse", tint: Color(hex: 0xFF5F57), title: "MX Master 3S",
                                            value: "9%", detail: L("Sắp hết pin, sạc ngay nhé.", "Almost out of battery, charge it now.")))
            save("notch-device-low", ZStack(alignment: .top) { ZBackdrop(); NotchRootView(model: notch.previewSurface) }, size, to: out)

            // Notch MacBook Air M4 (209 × 38) trên menu bar sáng: micro (HUD tên app), hẹn giờ lúc thu gọn và tab Hẹn
            // giờ lúc mở (kèm chấm micro / camera).
            func macShot(_ file: String, open: Bool = false, live: Bool = true, hud: NotchHUD? = nil) {
                notch.preview(open: open, track: live ? sampleTrack : nil, hud: hud, notch: CGSize(width: 209, height: 38))
                let s = CGSize(width: notch.previewSurface.expandedSize.width + 160, height: notch.previewSurface.expandedSize.height + 40)
                save("notch-mac-\(file)", ZStack(alignment: .top) {
                    MenuBarBackdrop(height: 39); NotchRootView(model: notch.previewSurface)
                }, s, to: out)
            }
            macShot("live")
            macShot("open", open: true)
            macShot("mic", live: false, hud: NotchHUD(symbol: "mic.fill", text: L("Zoom dùng micro", "Zoom is using the mic"),
                                                      color: ZTheme.orange.light, wide: true))
            notch.timer.start(minutes: 25)
            macShot("timer")
            notch.tab = .timer
            notch.previewPrivacy(mic: ["com.apple.Music"], camera: true)
            macShot("timer-open", open: true)
            notch.previewPrivacy(mic: [], camera: false)
            notch.timer.cancel()
            // Tab Hẹn giờ lúc chưa hẹn: vòng chọn số phút, các mốc, nút bắt đầu; rồi Pomodoro chưa chạy và đang chạy.
            notch.timer.mode = .timer
            macShot("timer-idle", open: true)
            notch.timer.mode = .pomodoro
            macShot("pomodoro-idle", open: true)
            notch.timer.startPomodoro()
            notch.timer.skipPhase()
            notch.timer.skipPhase()   // phiên 2
            macShot("pomodoro-open", open: true)
            notch.timer.cancel()
            notch.timer.mode = .timer
            notch.tab = .nowPlaying
            notch.preview(open: false, track: nil, hud: nil)
        }

        // Bảng các loài thú cưng và tư thế.
        let poses: [PetPose] = [.idle, .blink, .step(0), .step(1), .sleep]
        save("pets", VStack(alignment: .leading, spacing: 18) {
            ForEach(PetKind.allCases) { k in
                HStack(spacing: 22) {
                    Text(k.name).frame(width: 60, alignment: .leading)
                    ForEach(0..<poses.count, id: \.self) { i in PixelPet(kind: k, pose: poses[i], frame: i, pixel: 6) }
                }
            }
        }.padding(24).background(Color.black), nil, to: out)

        // Các khung Core Animation của từng vòng lặp (ảnh CGImage vẽ sẵn).
        save("pet-loops", VStack(alignment: .leading, spacing: 10) {
            ForEach([PetLoop.idle, .dance, .happy], id: \.stepDuration) { loop in
                HStack(spacing: 6) {
                    ForEach(Array(loop.steps.enumerated()), id: \.offset) { _, st in
                        if let img = PetArt.cat.image(st.pose, frame: st.frame, lift: st.lift, cell: 6) {
                            Image(decorative: img, scale: 2).overlay(Rectangle().stroke(.white.opacity(0.15)))
                        }
                    }
                }
            }
        }.padding(20).background(Color.black), nil, to: out)

        // HUD ⌥⇥ theo từng kiểu; ô đầu chọn để thấy tiêu đề ở cột sát mép (kiểu Biểu tượng app).
        let state = SwitcherState()
        state.items = sampleWindows
        for (name, style, selected) in [("switcher", SwitcherStyle.icons, 1), ("switcher-icons-edge", .icons, 0),
                                        ("switcher-thumbnails", .thumbnails, 1), ("switcher-titles", .titles, 1)] {
            state.style = style
            state.selected = selected
            state.columns = style.columns(count: state.items.count, area: CGSize(width: 1300, height: 760))
            // Ảnh giả cho vài cửa sổ; cửa sổ cuối không có ảnh để thấy chỗ thay bằng biểu tượng.
            state.thumbnails = style == .thumbnails
                ? Dictionary(uniqueKeysWithValues: state.items.dropLast().enumerated().map { ($1.id, sampleWindowShot($0)) }) : [:]
            save(name, SwitcherView(state: state, onSelect: { _ in }), nil, to: out)
        }

        if let clip = manager.module(ClipboardModule.self) {
            clip.previewItems()
            save("clipboard", ClipboardView(model: clip).frame(width: 420, height: 440), nil, to: out)
        }
    }

    /// Một ô 40×40 ở góc dưới trái màn hình chỉ chạy đúng một hoạt hình, để đo CPU từ bên ngoài.
    static func benchAnimation(_ kind: String, seconds: Double) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let track = NowPlayingTrack(bundleID: "", title: "t", artist: "a", album: "", isPlaying: true,
                                    duration: 200, position: 10, updatedAt: Date(), artwork: nil)
        let view: AnyView = switch kind {
        case "waveform": AnyView(NotchWaveform(track: track, height: 32))
        case "pet": AnyView(PetLoopView(kind: .cat, loop: .idle, pixel: 2).frame(width: 28, height: 30))
        // Thanh thời gian lượn sóng của trình phát (sóng Core Animation + TimelineView mỗi giây).
        case "scrubber": AnyView(NotchScrubber(track: track, tint: .pink, onSeek: nil).frame(width: 300))
        default: AnyView(Color.clear)
        }
        let width: CGFloat = kind == "scrubber" ? 320 : 40
        let w = NSPanel(contentRect: NSRect(x: 4, y: 4, width: width, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.backgroundColor = .black
        w.level = .statusBar
        w.contentView = NSHostingView(rootView: view.frame(width: width, height: 40).background(Color.black))
        w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static let sampleLyrics: [LyricLine] = [
        .init(time: 50, text: "Đèn đường vàng như tơ trên phố vắng"),
        .init(time: 58, text: "Gió đưa câu hát qua những mái hiên"),
        .init(time: 66, text: "Mình đi qua nhau như hai bến cảng"),
        .init(time: 76, text: "Sóng vẫn hát về một nơi bình yên"),
        .init(time: 84, text: "Và ta lại về bên bến cũ"),
    ]

    private static func snapshot(_ host: NSView, _ size: CGSize, to file: URL) {
        host.frame = NSRect(origin: .zero, size: size)
        if host.window == nil {
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = host
        }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    private static func save(_ name: String, _ view: some View, _ size: CGSize?, to out: URL) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        let s = size ?? host.fittingSize
        host.frame = NSRect(origin: .zero, size: s)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(ZTheme.navyBottom)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
        print("  \(name).png")
    }

    private static var sampleArtwork: NSImage {
        NSImage(size: NSSize(width: 160, height: 160), flipped: false) { r in
            NSGradient(colors: [NSColor(ZTheme.orange.light), NSColor(ZTheme.purple.dark), NSColor(ZTheme.navyTop)])?
                .draw(in: r, angle: -45)
            return true
        }
    }

    private static var sampleTrack: NowPlayingTrack {
        NowPlayingTrack(bundleID: "com.apple.Music", title: "Quiet Harbor", artist: "Lumen Drift", album: "Night Ferries",
                        isPlaying: true, duration: 205, position: 72, updatedAt: Date(), artwork: sampleArtwork)
    }

    /// Nền giả màn hình khoá: hình nền, ngày, đồng hồ lớn, widget ngay dưới.
    private static func lockBackdrop(_ widget: some View) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(hex: 0x3F5FB8), Color(hex: 0x7C5CB8), Color(hex: 0xC97F96)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 0) {
                Text(L("Thứ Năm, 19 tháng 11", "Thursday, November 19"))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 30)
                Text("9:41").font(.system(size: 84, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.9))
                widget.padding(.top, 16)
                Spacer(minLength: 0)
            }
        }
    }

    /// Ảnh giả của một cửa sổ cho kiểu Ảnh xem trước: thanh tiêu đề, vài dòng chữ, một khối màu.
    private static func sampleWindowShot(_ i: Int) -> NSImage {
        let hues = [ZTheme.blue, ZTheme.orange, ZTheme.green, ZTheme.purple]
        return NSImage(size: NSSize(width: 320, height: 200), flipped: true) { r in
            NSColor(white: 0.97, alpha: 1).setFill()
            r.fill()
            NSColor(white: 0.88, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: r.width, height: 22).fill()
            for (j, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: NSRect(x: 10 + j * 14, y: 7, width: 8, height: 8)).fill()
            }
            NSColor(white: 0.25, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 20, y: 40, width: 150, height: 14), xRadius: 4, yRadius: 4).fill()
            NSColor(white: 0.7, alpha: 1).setFill()
            for k in 0..<3 {
                NSBezierPath(roundedRect: NSRect(x: 20, y: 66 + k * 14, width: 120 - k * 20, height: 7), xRadius: 3, yRadius: 3).fill()
            }
            let hue = hues[i % hues.count]
            NSGradient(colors: [NSColor(hue.light), NSColor(hue.dark)])?
                .draw(in: NSBezierPath(roundedRect: NSRect(x: 180, y: 40, width: 120, height: 140), xRadius: 8, yRadius: 8), angle: 60)
            return true
        }
    }

    private static var sampleWindows: [SwitcherItem] {
        let apps = [("/Applications/Safari.app", "Safari", "zmac.vercel.app"),
                    ("/System/Applications/Notes.app", "Notes", "Việc tuần này"),
                    ("/System/Applications/Utilities/Terminal.app", "Terminal", "~/zMac — zsh"),
                    ("/System/Applications/Music.app", "Music", "Quiet Harbor"),
                    ("/System/Library/CoreServices/Finder.app", "Finder", "Downloads")]
        return apps.enumerated().map { i, a in
            SwitcherItem(id: CGWindowID(i + 1), pid: 1, element: AXUIElementCreateApplication(1), title: a.2,
                         appName: a.1, icon: NSWorkspace.shared.icon(forFile: a.0), isMinimized: i == 4, isHidden: false)
        }
    }
}
/// Menu bar sáng (như máy người dùng) trên nền tối: để thấy notch đặt vào menu bar ra sao.
private struct MenuBarBackdrop: View {
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color(red: 0.98, green: 0.93, blue: 0.94), Color(red: 0.95, green: 0.90, blue: 0.92)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: height)
            Color(red: 0.07, green: 0.12, blue: 0.17)
        }
    }
}
#endif
