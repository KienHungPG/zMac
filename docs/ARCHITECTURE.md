# Kiến trúc zMac

## Tiến trình

```
zMac.app (người dùng, menu bar, LSUIElement)
 ├─ Contents/MacOS/zMac          app: mọi module chạy chung một tiến trình
 ├─ Contents/MacOS/zmac-helper   daemon pin, được cài ra /Library/PrivilegedHelperTools
 ├─ Contents/MacOS/zmac-claude-hook   hook PermissionRequest của Claude Code (Claude Code gọi, không phải zMac)
 ├─ Contents/Frameworks/MediaRemoteAdapter.framework   đọc "Đang phát" (Vendor/MediaRemoteAdapter, BSD 3-Clause)
 └─ Contents/Resources/helper-install.sh, mediaremote-adapter.pl

com.zmac.helper (root, launchd, ProcessType=Background)
 └─ XPC Mach service "com.zmac.helper"  <──  zMac (BatteryModule)

/usr/bin/perl mediaremote-adapter.pl … stream   (tiến trình con, chỉ khi module Notch bật)
 └─ JSON qua stdout  ──>  zMac (NowPlayingAdapter)

claude (Claude Code) ── PermissionRequest ──> zmac-claude-hook
 └─ một dòng JSON qua ~/Library/Application Support/zMac/claude.sock (0600)  ──>  zMac (ClaudeModule)
    <── {"behavior":"allow|deny|none", "updatedPermissions"?} khi người dùng bấm trên notch
~/.claude.json (Claude Code tự lưu cachedUsageUtilization)  ──kqueue──>  zMac (ClaudeModule: hạn mức 5h / 7d)

zMac (TeamModule, chỉ khi đã vào team) ── WebSocket wss://<server người dùng nhập>/team/<team> ──> relay (Cloudflare Worker
 người dùng tự dựng); file: PUT / GET https://<server>/blob/<team>/<blob> (đã mã hoá trên máy)
```

Từ macOS 15.4 chỉ tiến trình của Apple đọc được MediaRemote. `/usr/bin/perl` là tiến trình của Apple: nó nạp
framework đi kèm app và đẩy bài đang phát (kèm ảnh bìa) ra stdout mỗi khi có thay đổi. Khoảng 6 MB, 0% CPU khi rảnh.
Adapter không chạy được thì notch lùi về distributed notification của Music / Spotify. Kể cả khi adapter chạy, notch vẫn
nghe Music / Spotify: macOS chỉ báo một trình phát (cái giành quyền gần nhất, ví dụ video Brave đã tạm dừng) trong khi
Spotify vẫn phát. `NowPlayingMonitor.pick` ưu tiên trình đang phát thật; khi đó lệnh phát / tua đi bằng `osascript` tới
thẳng Music / Spotify (quyền Automation, hỏi một lần). Music / Spotify chỉ báo khi đổi trạng thái, nên lúc trình macOS
chọn không phát thì hỏi trạng thái một lần bằng AppleScript. Ảnh bìa Spotify trong trường hợp này chỉ có qua mạng
(`artwork url` → i.scdn.co, URLSession ephemeral), là tuỳ chọn tắt sẵn. Cách build và cập nhật:
`Vendor/MediaRemoteAdapter/VENDORED.md`.

Hook Claude Code: zMac không chạy (không có socket) thì hook thoát 0 ngay (khoảng 10 ms), không in gì, Claude Code
hỏi trong terminal như thường. Hook chỉ in quyết định khi người dùng bấm Cho phép / Từ chối; hết 520 s (dưới timeout
540 s ghi trong settings.json) thì tự thoát. Người dùng trả lời trong terminal thì Claude Code huỷ hook, socket đóng,
thẻ trên notch tự mất. Hook chỉ được ghi vào `~/.claude/settings.json` khi bấm "Kết nối" (sao lưu thành
`settings.json.zmac-backup`), "Gỡ kết nối" chỉ bỏ đúng mục có `zmac-claude-hook`. Đã kết nối (chưa Gỡ) thì bản cài trong
Applications theo dõi settings.json bằng kqueue và tự nối lại khi hook bị cũ, đổi đường dẫn hay bị xoá (tối đa 3 lần mỗi
lần chạy, tắt bằng "Tự kết nối lại"); bản chạy thử ở `.build/`, `build/` không tự ghi.

Hạn mức 5 giờ / 7 ngày (gói Pro / Max): Claude Code tự gọi API lấy số và lưu ở `cachedUsageUtilization` trong
`~/.claude.json`. zMac chỉ theo dõi file đó bằng `DispatchSource.makeFileSystemObjectSource` (gom các lần ghi sát nhau,
mở lại khi file bị thay), không đọc Keychain, không gọi mạng, chạy với cả bản VS Code (bản này không chạy statusLine,
nên không lấy số từ statusLine được). Claude Code chỉ làm mới số này khi người dùng xem mức dùng; số cũ hơn 30 phút
hiện mờ (hẹn một lần ở mốc 30 phút). Tuỳ chọn tắt sẵn `ClaudeLiveUsage`: đọc token "Claude Code-credentials" trong
Keychain (luồng nền, macOS hỏi quyền) rồi gọi `api.anthropic.com/api/oauth/usage`, chỉ theo sự kiện (mở app, mở notch,
hook PostToolUse / Stop), tối đa 2 phút một lần; không bao giờ làm mới token. Gộp với số trong file theo tài khoản và
giờ lấy (`ClaudeUsage.newer`). Lúc đặt lại được hẹn đúng một lần bằng `asyncAfter(wallDeadline:)`, không timer lặp. Thử server mà không cần notch:
`ZMAC_CLAUDE_SOCKET=/đường/dẫn.sock .build/debug/zMac --claude-selftest 10` rồi đưa JSON vào `.build/debug/zmac-claude-hook`
với cùng biến môi trường. Thêm `ZMAC_CLAUDE_CONFIG=/file.json` để thử phần theo dõi hạn mức với một file giả.

TeamLink (`Modules/TeamLinkCore.swift` thuần, có test; `TeamLink.swift` module; `TeamLinkViews.swift` tab notch và
Cài đặt): giao thức TeamLink v1 để nhắn với các máy khác cùng team. Chuỗi ký, nhãn HKDF và tiền tố mã mời là hằng trong
`TeamWire`, không được đổi vì phải khớp từng byte với máy khác (test so với vector sinh bằng Node crypto). Mỗi máy một
khoá Ed25519 (ký) + X25519 (mở khoá tin), lưu một mục Keychain `com.zmac.app.teamlink`; mã máy = 16 hex đầu SHA-256 khoá
ký. Admin ký bản ghi thành viên, máy khác ghim mã máy admin (từ mã mời) và bỏ mọi bản ghi không do máy đó ký. Mỗi tin:
khoá ChaChaPoly ngẫu nhiên, bọc riêng cho từng máy nhận bằng HKDF(X25519), người gửi ký cả phong bì; server chỉ chuyển
tiếp, giữ tin cho máy offline. File mã hoá trước khi tải lên (tối đa 90 MB), nhận xong ghi vào Downloads kèm cờ
quarantine, không mở. Lịch sử 500 tin mã hoá trong `Application Support/zMac/TeamLink/<sha256>.history` (khoá dẫn từ
khoá X25519 của máy). Khoá đọc trên luồng nền (`TeamStore.readIdentity(then:)`): chứng chỉ tự ký nên mỗi bản build
mới bị macOS hỏi lại quyền Keychain, đọc trên main thì cả app đứng hình tới khi người dùng bấm. Nối lại theo sự kiện: `NWPathMonitor` có mạng lại, `NSWorkspace.didWakeNotification`, socket đóng
thì lùi 2 s → 5 phút (hẹn một lần). Ping 5 phút một lần (hẹn một lần, leeway 30 s) chỉ khi đang nối, để server không
đóng socket im lặng. Thử không cần giao diện: `.build/debug/zMac --team-selftest THƯ_MỤC GIÂY create SERVER TEAM | join MÃ
| listen` (cờ `--approve --invite --say --to --knock --file --name`), khoá và lịch sử nằm trong THƯ_MỤC, không đụng
Keychain hay defaults.

Chỉ một zMac chạy cùng lúc: `main.swift` giữ `flock` trên `~/Library/Application Support/zMac/zMac.lock` (tự nhả khi
thoát hay crash). Bản mở sau tự thoát trước khi đăng ký phím tắt hay notch. Các cờ dòng lệnh (`--diagnose`,
`--render-ui`…) chạy trước bước này nên vẫn dùng được khi app đang chạy.

Daemon chỉ nhận kết nối từ app có bundle id `com.zmac.app` và ký cùng chứng chỉ với nó
(`setCodeSigningRequirement`). Nếu daemon ký ad-hoc, nó chỉ kiểm bundle id.

Tự cập nhật (`App/Updater.swift`, tắt sẵn): GitHub Releases `releases/latest` → `zMac-X.Y.Z.zip` + `.zip.sig`.
Chữ ký Ed25519 (CryptoKit) trên nguyên file zip, khoá công khai `ZMUpdatePublicKey` trong Info.plist (build.sh lấy từ
`Resources/update-public-key.txt`). Kiểm lúc mở app và khi máy thức dậy, tối đa một lần mỗi ngày. Cài: `ditto -x -k`,
kiểm bundle id + phiên bản, rồi `/bin/sh` chờ PID cũ thoát, đổi app (hỏng thì trả bản cũ) và `open`.
Ký và đóng gói: `scripts/update-sign.swift`, `scripts/make-release.sh` (chỉ in lệnh `gh release create`).
Giao diện ở trang Cài đặt → Giới thiệu (`App/About.swift`): bật tự kiểm tra, kiểm tra ngay, cài; dải báo bản mới trong
popover menu bar (`UpdateBanner`).

## Target SwiftPM

| Target | Vai trò |
|---|---|
| `CSMC` (C) | Đọc/ghi AppleSMC. Struct 80 byte phải đúng layout nên viết bằng C. |
| `ZMacShared` | `SMC`, `BatteryReader`, `BatteryPolicy`, `HelperStatus`, `ChargeLogic` (hàm thuần), giao thức XPC |
| `zMac` | App |
| `zmac-helper` | Daemon |
| `zmac-claude-hook` | Hook PermissionRequest của Claude Code, chỉ Foundation |
| `zMacTests` | swift-testing: `ChargeLogic`, `SnapGeometry`, `NowPlayingAdapter`, `KeyCombo`, Claude, lời bài hát, thú cưng, cập nhật, phím media, pin yếu, link họp, TeamLink, hẹn giờ, Pomodoro, tab Điều khiển, tab Hệ thống, thêm nhanh vào Lịch |

## Module

Mỗi module là một class `@MainActor @Observable` theo giao thức `ZModule` (`Sources/zMac/App/Modules.swift`):

- `start()` đăng ký phím tắt, listener, cửa sổ; `stop()` gỡ hết. `ModuleManager` chỉ tạo object khi module bật,
  tắt là `stop()` rồi bỏ tham chiếu.
- `unavailableReason`: lý do phần cứng / hệ điều hành không hợp. Có lý do thì module ẩn và không bao giờ chạy.
- `settingsView()` trả về `Form` (dùng `moduleForm {}`), `quickView()` là phần trong popover menu bar.

| File | Module | Cơ chế chính |
|---|---|---|
| `Switcher.swift` | Chuyển cửa sổ | AX liệt kê song song theo app, z-order từ `CGWindowListCopyWindowInfo`, focus qua SkyLight `_SLPSSetFrontProcessWithOptions`; cửa sổ ở Space khác lấy từ SkyLight (AX không trả về), phần tử AX nhớ từ lần liệt kê trước |
| `Snap.swift` | Chia cửa sổ | `SnapGeometry` (hàm thuần) + AX set position/size; kéo ra mép bằng global monitor chuột trái |
| `Clipboard.swift` | Clipboard | Kiểm tra `changeCount` với nhịp thích ứng, panel non-activating nhận phím, dán bằng ⌘V giả lập |
| `Display.swift`, `DisplayDDC.swift` | Màn hình | DisplayServices (màn tích hợp), DDC/CI qua IOAVService, gamma (phần mềm), `CGDisplayCopyAllDisplayModes` |
| `Battery.swift` | Pin | IOPS run loop source, XPC tới daemon |
| `Devices.swift`, `LogitechHIDPP.swift` | Pin thiết bị | IOKit `IOPropertyExistsMatch: BatteryPercent` (phụ kiện Apple, Bluetooth chuẩn) với matching notification; IOBluetooth connect / disconnect notification, pin AirPods qua KVC `batteryPercentLeft/Right/Case/Single` (kiểm `responds(to:)` trước, chỉ sau khi có quyền Bluetooth, hỏi bằng CoreBluetooth); `GCController` connect / disconnect, chỉ nghe sau khi IOKit thấy tay cầm HID (Generic Desktop GamePad / Joystick / Multi-axis), vì chỉ cần nghe thông báo GameController là AppKit giữ tới 4.096 sự kiện chuột / phím gần nhất của app (vài MB); Logitech HID++ qua IOHIDManager (vendor 0x046D, usage page 0xFF00): chỉ hỏi (ping, 0x0005 tên / loại, 0x1004 / 0x1000 / 0x1001 pin), không ghi thanh ghi nào của đầu thu, nhận sự kiện pin thiết bị tự gửi. Đọc lại khi kết nối, mở notch (Logitech tối đa mỗi phút), máy thức; AirPods đọc thêm sau 3 s và 10 s (hẹn một lần). HUD chỉ khi thiết bị vắng ≥ 10 phút |
| `Audio.swift`, `AudioTap.swift` | Âm thanh | CoreAudio listener, process tap + aggregate device riêng tư khi cần; mỗi tiến trình âm thanh nghe `IsRunningOutput` / `IsRunningInput` để báo Notch app đang phát / đang dùng micro |
| `Notch.swift`, `NotchSurface.swift`, `NotchViews.swift`, `NotchNowPlaying.swift`, `NowPlayingAdapter.swift`, `NotchTimer.swift`, `NotchPrivacy.swift`, `NotchControls.swift`, `NotchControlsLists.swift` | Notch | NSPanel trên notch (khung cửa sổ có thể lệch trái, canvas SwiftUI luôn căn giữa notch), NSTrackingArea, mediaremote-adapter (stream JSON, gửi lệnh phát / chuyển bài); luôn nghe thêm distributed notification Music/Spotify (`pick` chọn trình đang phát thật, AppleScript điều khiển khi macOS giữ app khác), phím media. Không có bài đang phát mà app vẫn phát ra loa ≥ 3 giây (họp Meet, Zoom) thì hiện icon app + sóng: module Âm thanh báo `activeApps` (listener `kAudioProcessPropertyIsRunningOutput`), `AudioActivity.pick` chọn, mốc 3 giây hẹn một lần. Màn hiện chọn theo UUID (`notch.screen`, rỗng = tự động). Màn không có notch: bỏ `.fullScreenAuxiliary` thì macOS tự không vẽ panel lên Space toàn màn hình (không theo dõi gì). Cuộn trên dải trên cùng chỉnh âm lượng, chuột giữa phát / dừng (`scrollWheel` / `otherMouseDown` của `NotchHostingView`). Nhiều màn (`notch.screen` = `all`): mỗi màn một `NotchSurface` (panel, kích thước, mở / thu, rê chuột), nội dung dùng chung ở `NotchModule`, view đọc qua `@dynamicMemberLookup`; HUD và thẻ nhắc hiện ở mọi màn đang thu gọn, Claude / TeamLink mở ở màn có con trỏ. Micro: module Âm thanh nghe thêm `kAudioProcessPropertyIsRunningInput`, app mới dùng micro thì hiện tên app; camera: `CameraWatcher` nghe `kCMIODevicePropertyDeviceIsRunningSomewhere` (CoreMediaIO, không mở camera, không biết app nào). Trình phát: ảnh bìa, tên / ca sĩ, nút điều khiển kèm âm lượng loa (`PlayerVolume`, đọc từ module Âm thanh, không thêm listener) và nút Lời; dưới là thanh thời gian cả chiều ngang. Thanh thời gian (`NotchScrubber` / `WavyProgressView`): phần đã phát là sóng CAShapeLayer dịch ngang lặp (render server), không biết thời lượng (video trình duyệt, livestream) thì sóng chạy cả thanh, không tua; tiến độ cập nhật mỗi giây (`TimelineView`, chỉ lúc mở và đang phát) trượt 1 s bằng CATransaction; đo `--bench-anim scrubber`: 0,2% CPU, 2 lần đánh thức / s. Cỡ lúc mở dùng chung cho mọi tab (`NotchSurface.expandedSize`: ngang ít nhất 680, nội dung cao `openContentHeight` 176): chuyển tab không co giãn, chỉ thẻ Claude có câu hỏi / kế hoạch dài mới cao thêm. Hẹn giờ (`NotchTimer`): chế độ Hẹn giờ / Pomodoro (`Pomodoro.next`: 4 phiên tập trung xen nghỉ ngắn, rồi nghỉ dài 15 phút, hết thì dừng; mỗi lần chuyển pha báo trên notch + chuông, đếm phiên trong ngày ở `notch.pomodoroDay` / `notch.pomodoroCount`, vòng cam khi tập trung, xanh khi nghỉ); tab căn giữa; chưa hẹn thì vòng là chỗ chọn số phút (− / +, `TimerMath.step`, nhớ ở `notch.timerMinutes`, vòng sáng theo mặt 60 phút), đang chạy có giờ xong và +1 / +5; một mốc kết thúc, `asyncAfter(wallDeadline:)` một lần, vòng đếm ngược `CABasicAnimation`, số phút đổi bằng `TimelineView(.explicit)`, đồng hồ giây chỉ lúc mở |
| `NotchControls.swift` | Notch (tab Điều khiển) | Âm lượng + chọn loa (CoreAudio, như phím âm lượng), độ sáng màn của notch đang mở hoặc màn chọn (module Màn hình, không có thì DisplayServices cho màn tích hợp), pin, ô Wi-Fi (CoreWLAN `setPower` trên luồng nền), Bluetooth, micro (tắt tiếng thiết bị vào mặc định), Night Shift, chế độ tối, giữ máy thức. Chỉ đọc khi tab hiện; listener Core Audio và `AppleInterfaceThemeChangedNotification` chỉ sống khi có notch đang hiện tab (`show(on:)` / `hide(on:)`, thu notch cũng gỡ). Chọn loa / màn, danh sách Wi-Fi / Bluetooth là trang trong notch (`go(_:)`), không dùng menu (menu mở thì notch tưởng chuột đã ra ngoài và thu lại). `NotchControlsLists.swift`: model trang Wi-Fi / Bluetooth chỉ sống khi trang mở. Wi-Fi: tên mạng cần quyền Vị trí (`LocationPermission`, chỉ `requestWhenInUseAuthorization`, không bao giờ lấy vị trí); quét một lần lúc mở (đưa `cachedScanResults` lên trước) và khi bấm làm mới, trên luồng nền; mạng đã lưu / mạng mở thì `associate(password: nil)`, mạng mới thì ô mật khẩu ngay trong notch (panel chỉ nhận bàn phím khi ô này hiện, `NotchSurface.acceptsKeyboard`), mật khẩu không lưu; mạng doanh nghiệp mở Cài đặt. Bluetooth: `pairedDevices`, `openConnection(target)` bất đồng bộ / `closeConnection`, nghe kết nối / ngắt bằng `BluetoothBatteryWatcher` khi trang mở, % pin lấy từ module Pin thiết bị. Ô thiếu API thì ẩn. Không có: Airplane mode (macOS không có), bật Low Power Mode (cần root) |
| `NotchActivity.swift` | Notch (tab Hệ thống) | CPU (`host_statistics`), RAM (`host_statistics64`, như "Bộ nhớ đã dùng" của Activity Monitor), GPU (IOAccelerator `PerformanceStatistics`), đĩa (IOBlockStorageDriver `Statistics`), mạng (`getifaddrs`, chỉ en*), nhiệt độ chip (4 cảm biến "PMU tdie" qua IOHIDEventSystemClient, 5 giây một lần), app tốn nhất (`proc_pid_rusage` từng tiến trình của người dùng, gộp về app chủ bằng `responsibility_get_pid_responsible_for_pid`, nhớ theo pid), X = `terminate()` như ⌘Q. Lấy mẫu mỗi giây trên hàng đợi nền CHỈ khi tab đang hiện (`show(on:)` / `hide(on:)`, thu notch cũng dừng); một lần khoảng 6 ms |
| `MediaKeys.swift` | Notch (âm lượng, độ sáng) | Event tap chỉ NX_SYSDEFINED, nuốt phím âm lượng / độ sáng rồi tự chỉnh (CoreAudio, DisplayServices, module Màn hình) và hiện HUD có thanh mức trên notch; phím có ⌘ ⌃ ⌥ trả cho macOS |
| `Calendar.swift`, `CalendarQuickAdd.swift`, `NotchCalendarTab.swift` | Lịch | EventKit (mọi tài khoản trong app Lịch, kể cả Google qua Tài khoản internet; lịch tắt lưu ở `calendar.hidden`), chỉ đọc khi notch mở và tab Lịch hiện (`setVisible` đếm số view); tab Lịch: lưới cả tháng (6 tuần, ngày đầu tuần theo vùng), sự kiện + lời nhắc của ngày chọn (quyền Lời nhắc riêng, `fetchReminders` trên luồng nền, chỉ khi tab hiện; hôm nay có cả việc quá hạn), bấm vòng tròn là xong (có Hoàn tác), ô Thêm nhanh: `QuickAdd.parse` (hàm thuần, có test) đọc tiếng Việt có / không dấu, phần tiếng Anh còn sót nhờ NSDataDetector (chỉ nhận khớp ASCII: nó đọc "thử 2" thành thứ Hai), lưu sự kiện 1 giờ / cả ngày hoặc lời nhắc (có giờ thì kèm báo thức); hộp hỏi quyền đang mở thì notch giữ mở (`NotchModule.holdsOpen`); `EKEventStoreChanged`, `NSCalendarDayChanged` chỉ đánh dấu cũ lúc notch đóng; link Meet / Zoom / Teams / Webex bằng `MeetingLink` (hàm thuần) |
| `Claude.swift` | Claude Code | Unix socket nghe bằng DispatchSource, mỗi yêu cầu giữ kết nối tới khi bấm; giữ notch mở (`setClaudeAttention`) và hiện thẻ duyệt thay tab nhạc. AskUserQuestion hiện câu hỏi kèm lựa chọn, ExitPlanMode hiện kế hoạch; hai công cụ này phải trả `allow` kèm `updatedInput` (input gốc, thêm `answers` dạng câu hỏi → nhãn, chọn nhiều nối ", "), hook chuyển nguyên trường đó. Hạn mức chỉ hiện khi `cachedUsageUtilization.accountUuid` trùng tài khoản đang đăng nhập |
| `TeamLinkCore.swift`, `TeamLink.swift`, `TeamLinkViews.swift` | TeamLink | `URLSessionWebSocketTask` (ephemeral) tới server người dùng nhập, chỉ khi đã có team; tab TeamLink trên notch (danh sách người, khung chat, trả lời nhanh khi bị gõ cửa). Panel notch chỉ thành key khi tab này đang mở để gõ chữ (`NotchPanel.allowsKey`), Esc hay đóng notch thì trả key. Tin mới khi không xem: số chưa đọc trên tab và thẻ trên notch (`showTeamAlert`), bấm vào mở đúng cuộc trò chuyện |
| `NotchLockScreen.swift` | Notch (màn hình khoá) | Tắt sẵn. Bật thì nghe `com.apple.screenIsLocked` / `screenIsUnlocked` và màn hình ngủ / thức. Đang khoá, màn hình sáng, có bài (tuỳ chọn: chỉ khi đang phát) thì tạo NSPanel không thành key, đưa vào một Space SkyLight riêng mức tuyệt đối 400 (trên lớp khoá); mở khoá, màn hình ngủ hay hết bài thì đóng panel, huỷ view, ẩn và huỷ Space. Thanh tiến độ là `CABasicAnimation` tới cuối bài, không TimelineView |
| `Lyrics.swift` | Notch (lời dưới trình phát) | Không có nút bật / tắt: đã bật lời bài hát (`notch.lyrics`) thì mọi bài có hai dòng (đang hát, dòng kế) dưới trình phát, không có lời thì báo không tìm thấy; chưa bật thì chỗ đó hỏi Bật / Không (`notch.lyricsDismissed`), notch cao thêm (`showsInlineLyrics`). lrclib.net qua URLSession ephemeral, chỉ khi notch mở ở tab Nhạc (`.task(id:)`), tối đa 5 yêu cầu mỗi bài, cache trong bộ nhớ 30 bài; đổi dòng bằng `TimelineView(.explicit)` |
| `Pet.swift`, `PetSprites.swift` | Thú cưng | Lưới ký tự 14 cột (vẽ nửa trái, lật gương) vẽ bằng Canvas; chỉ số No / Vui tính từ mốc thời gian, không timer; chỉ chuyển động khi tab mở hoặc vài giây sau sự kiện ở notch |
| `KeepAwake.swift` | Giữ máy thức | IOPMAssertion + một hẹn giờ một lần |

## Nguyên tắc tối ưu (giữ khi sửa code)

1. **Không làm gì khi rảnh.** Không timer lặp, không vòng kiểm tra. Dùng sự kiện: IOKit (`IOPSNotificationCreateRunLoopSource`,
   interest notification), CoreAudio property listener, `NSWorkspace` notification, distributed notification,
   `CGDisplayRegisterReconfigurationCallback`, NSTrackingArea.
   Ngoại lệ: clipboard (macOS không có sự kiện), 0,5 s khi có thao tác, 2 s khi rảnh trên 30 s, dừng khi màn hình ngủ,
   leeway 50% để gộp lần đánh thức. TeamLink khi đang nối: ping 5 phút một lần (leeway 30 s), vì server đóng socket không báo. Tab Hệ thống của notch: lấy mẫu mỗi giây (leeway 200 ms) chỉ khi tab đang hiện, vì macOS không báo sự kiện khi tải CPU / mạng đổi.
   Tiến trình adapter "Đang phát" là tiến trình riêng duy nhất ngoài daemon pin: cũng theo sự kiện, chỉ chạy khi bật Notch,
   `stop()` dừng nó, app thoát thì `stopAll()` dừng theo.
2. **Không nằm trên đường đi của input.** Phím tắt là Carbon hotkey, không dùng `CGEventTap`. Ngoại lệ duy nhất (người
   dùng đồng ý 2026-11-17): `MediaKeyTap` chỉ đăng ký NX_SYSDEFINED để thay HUD âm lượng / độ sáng, phím chữ và chuột
   không đi qua; không thêm loại sự kiện nào khác vào mask. Global monitor chỉ thụ động,
   và chỉ cài khi cần (đang giữ ⌥ trong ⌥Tab, kéo chuột trái cho chia cửa sổ).
3. **Chỉ làm nặng khi người dùng cần.** Tap âm thanh chỉ khi app khác 100% / tắt tiếng / đổi loa. ⌥Tab mặc định kiểu Biểu tượng app; chỉ kiểu Ảnh xem trước mới chụp màn hình.
   I/O DDC trên hàng đợi nền, chỉ gửi giá trị cuối khi kéo thanh trượt.
4. **View ẩn là view chết.** Popover, Cài đặt, bảng clipboard huỷ `contentView` / `contentViewController` khi đóng.
   Notch gỡ cây view lúc mở khi thu gọn. HUD ⌥Tab giữ panel nhưng xoá dữ liệu.
5. **Theo phần cứng.** `Hardware` dò pin, notch, nhân P/E, macOS; SMC key được dò lúc chạy (`CHTE` / `CH0B`, `CHIE` / `CH0I`).
6. **Không để lại hậu quả khi thoát.** SIGTERM đi qua `applicationWillTerminate`: trả ⌘Tab hệ thống, trả gamma, gỡ tap.
   Daemon nhận SIGTERM thì cho sạc lại và bật adapter.

## Đo đạc

- Trang Cài đặt → Hiệu năng: footprint, CPU, idle wakeups/s của chính zMac (chỉ đo khi trang mở).
- Dòng lệnh: `top -l 4 -s 5 -pid $(pgrep -x zMac) -stats pid,cpu,mem,idlew,th` và `footprint $(pgrep -x zMac)`.
- `zMac --diagnose`: phần cứng, API riêng nạp được, màn hình/DDC, pin/SMC, thiết bị âm thanh, thời gian liệt kê cửa sổ.

## API riêng (nạp bằng `dlsym`, thiếu thì lùi về cách công khai)

| API | Dùng cho | Thiếu thì |
|---|---|---|
| `_AXUIElementGetWindow` | AX element → CGWindowID | không có ⌥Tab |
| `_SLPSSetFrontProcessWithOptions`, `SLPSPostEventRecordTo` | Focus đúng cửa sổ | `NSRunningApplication.activate()` |
| `SLSSetSymbolicHotKeyEnabled` | Tắt ⌘Tab hệ thống khi thay thế | không thay được ⌘Tab |
| `SLSCopyManagedDisplaySpaces`, `SLSCopyWindowsWithOptionsAndTags`, `SLSWindowQuery*`, `SLSWindowIterator*` | Cửa sổ ở Space khác cho ⌥Tab (lọc theo tag như yabai) | chỉ thấy Space hiện tại |
| `SLSMainConnectionID`, `SLSSpaceCreate`, `SLSSpaceSetAbsoluteLevel`, `SLSShowSpaces`, `SLSHideSpaces`, `SLSSpaceAddWindowsAndRemoveFromSpaces`, `SLSSpaceDestroy` | Trình phát trên màn hình khoá (Space riêng mức 400, cách của SkyLightWindow) | tuỳ chọn bị khoá, ghi rõ trong Cài đặt |
| `DisplayServicesGet/SetBrightness` | Độ sáng màn tích hợp | không chỉnh màn tích hợp |
| `IOAVServiceCreateWithService`, `IOAVServiceRead/WriteI2C` | DDC/CI | làm tối bằng gamma |
| `IOBluetoothPreferenceGet/SetControllerPowerState` | Ô Bluetooth (cách của blueutil) | ẩn ô |
| `SLSGet/SetAppearanceThemeLegacy` | Ô chế độ tối | ẩn ô |
| `CBBlueLightClient` (CoreBrightness, `getBlueLightStatus:` byte 1 = đang bật, `setEnabled:`) | Ô Night Shift | ẩn ô |
| `IOHIDEventSystemClientCreate`, `…SetMatching`, `…CopyServices`, `IOHIDServiceClientCopyProperty` / `CopyEvent`, `IOHIDEventGetFloatValue` | Nhiệt độ chip trong tab Hệ thống | không hiện nhiệt độ |
| `responsibility_get_pid_responsible_for_pid` | Gộp helper process về app | dùng pid gốc |
| MediaRemote, qua mediaremote-adapter trong tiến trình perl | Bài đang phát, ảnh bìa, phát / chuyển bài | Music/Spotify qua distributed notification, phím media |
