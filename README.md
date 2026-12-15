<div align="center">

<img src="website/assets/icon.png" width="112" alt="Icon zMac">

# zMac

**Một app menu bar thay cho bảy app trên macOS.**<br>
Nhẹ, miễn phí, mã nguồn mở.

[![Tải zMac](https://img.shields.io/badge/T%E1%BA%A3i%20v%E1%BB%81-zMac.dmg-FF8052?style=for-the-badge&logo=apple&logoColor=white)](https://zmac.vercel.app/#install)
[![Trang web](https://img.shields.io/badge/Trang%20web-zmac.vercel.app-49ABE1?style=for-the-badge&logo=safari&logoColor=white)](https://zmac.vercel.app)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-282b59?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-282b59)
![Swift](https://img.shields.io/badge/Swift-5.10-F05138?logo=swift&logoColor=white)
![Bộ nhớ 24 MB](https://img.shields.io/badge/b%E1%BB%99%20nh%E1%BB%9B-24%20MB-2DC480)
![MIT](https://img.shields.io/badge/gi%E1%BA%A5y%20ph%C3%A9p-MIT-E171E0)

<img src="docs/images/hero.jpg" width="880" alt="Notch đang phát nhạc, hạn mức Claude và HUD chuyển cửa sổ ⌥⇥ của zMac">

</div>

> **English:** zMac is a lightweight macOS menu bar app that replaces AltTab, Rectangle, Maccy, BetterDisplay, AlDente,
> FineTune and NotchNook with a single 24 MB process. Its notch also shows lyrics, your calendar, volume and brightness,
> and approves Claude Code permission requests. Free and open source (MIT), with a Vietnamese and English interface.

## Có gì bên trong

| | Tính năng | Thay cho | Làm gì |
|:-:|---|---|---|
| 🪟 | **Chuyển cửa sổ** | AltTab | `⌥⇥` duyệt từng cửa sổ ở mọi Space (3 kiểu: ảnh xem trước, biểu tượng app, tiêu đề), `` ⌥` `` cửa sổ của app hiện tại, tuỳ chọn thay `⌘⇥` |
| 📐 | **Chia cửa sổ** | Rectangle | `⌃⌥` + phím: nửa, góc, phần ba, phóng to, căn giữa, chuyển màn hình; kéo ra mép để xếp |
| 📋 | **Lịch sử clipboard** | Maccy | `⌘⇧C` mở lịch sử, tìm, ghim, dán; bỏ qua mật khẩu |
| 🖥️ | **Màn hình** | BetterDisplay | Độ sáng màn ngoài (DDC hoặc làm tối bằng phần mềm), độ phân giải, HiDPI |
| 🔋 | **Pin** | AlDente | Giới hạn sạc, sailing, chống nóng, xả về ngưỡng, sạc đầy một lần |
| 🎧 | **Pin thiết bị** | AirBuddy | Pin chuột, bàn phím, trackpad, AirPods (trái, phải, hộp), tay cầm PS / Xbox, Logitech qua đầu thu Unifying / Bolt / Lightspeed: hiện trên notch khi kết nối, báo khi sắp hết pin |
| 🔊 | **Âm thanh** | FineTune | Âm lượng và loa riêng từng app, đổi thiết bị vào ra |
| 🎵 | **Notch** | NotchNook | Nhạc đang phát với ảnh bìa (mọi trình phát, kể cả trình duyệt) và lời bài hát; tab Điều khiển (âm lượng, độ sáng, Wi-Fi, Bluetooth, micro, Night Shift, chế độ tối); Hẹn giờ và Pomodoro; tab Hệ thống (CPU, RAM, GPU, đĩa, mạng, app tốn nhất); kệ file; âm lượng và độ sáng thay HUD macOS; báo pin khi cắm sạc, cảnh báo pin yếu |
| 📅 | **Lịch** | Itsycal | Tab Lịch trên notch: cả tháng, sự kiện và lời nhắc trong ngày, thêm nhanh bằng câu như "họp 15:30 mai", nút vào Meet / Zoom / Teams |
| 💬 | **TeamLink** | | Nhắn tin, gõ cửa, gửi file tới notch của đồng đội; mã hoá đầu cuối, qua server relay bạn tự dựng trên Cloudflare |
| ✳️ | **Claude Code** | | Claude xin quyền thì notch mở ra để Cho phép / Từ chối; Claude hỏi lại hay xin duyệt kế hoạch thì chọn ngay trên notch; hạn mức 5 giờ / 7 ngày |
| 🐾 | **Thú cưng** | | Mèo, cún, slime hay gà con pixel sống ở notch: cho ăn, vuốt ve, chơi để lên cấp |
| ☕ | **Giữ máy thức** | Amphetamine | Không cho máy ngủ trong khoảng thời gian bạn chọn |

Tính năng nào không dùng thì tắt: module tắt không được tạo ra nên không tốn RAM hay CPU.

## Notch

<p align="center"><img src="docs/images/notch-collapsed.png" width="560" alt="Notch thu gọn: ảnh bìa và sóng nhạc bên trái, thú cưng bên phải"></p>

Lúc thu gọn, notch hiện bài đang phát ở bên trái và thú cưng (hoặc vòng hẹn giờ) ở bên phải. Rê chuột (hoặc bấm)
để mở. Các tab: Nhạc, Điều khiển, Lịch, Kệ file, Hẹn giờ, Hệ thống, Thú cưng, TeamLink; tab nào cũng cùng một cỡ nên
chuyển tab notch không co giãn. Tab Nhạc có ảnh bìa, nút điều khiển kèm âm lượng, thanh thời gian lượn sóng; bật lời
bài hát một lần thì dòng đang hát hiện ngay bên dưới, không có lời thì báo không tìm thấy (lấy từ
<a href="https://lrclib.net">lrclib.net</a>, chỉ khi mở notch ở tab Nhạc). Khoá máy khi đang nghe nhạc thì ngay dưới
đồng hồ có thể hiện một widget gọn hoặc trình phát đầy đủ kèm lời (Cài đặt → Notch → Trên màn hình khoá, tắt sẵn).

<p align="center"><img src="docs/images/notch-open.png" width="760" alt="Notch mở ở tab Nhạc: ảnh bìa, nút điều khiển, thanh thời gian lượn sóng, lời bài hát bên dưới"></p>

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/images/notch-claude.png" alt="Thẻ duyệt quyền Claude Code trên notch"><br>
<b>Duyệt quyền Claude Code.</b> Claude muốn chạy lệnh hay sửa file thì notch tự mở với đúng lệnh đó.
Trả lời trong terminal cũng được, thẻ tự biến mất. Bấm Kết nối trong Cài đặt là xong.
</td>
<td width="50%" valign="top">
<img src="docs/images/notch-controls.png" alt="Tab Điều khiển trên notch"><br>
<b>Điều khiển.</b> Âm lượng và chọn loa, độ sáng màn đang xem, pin; bật tắt Wi-Fi, Bluetooth, micro, Night Shift,
chế độ tối. Dấu › mở danh sách mạng Wi-Fi (gõ mật khẩu ngay trong notch) và thiết bị Bluetooth.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/images/notch-calendar.png" alt="Tab Lịch trên notch"><br>
<b>Lịch.</b> Cả tháng, sự kiện và lời nhắc trong ngày (bấm vòng tròn là xong). Gõ "gọi mẹ 6h chiều" hay "họp thứ 5
tuần sau", có dấu hay không dấu, là thêm vào Lịch hoặc Lời nhắc.
</td>
<td width="50%" valign="top">
<img src="docs/images/notch-activity.png" alt="Tab Hệ thống trên notch"><br>
<b>Hệ thống.</b> CPU kèm nhiệt độ chip, RAM, GPU, đĩa, mạng với đồ thị 60 giây; app tốn nhất theo CPU hay bộ nhớ,
bấm X để thoát. Chỉ lấy số khi tab đang mở.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/images/notch-pomodoro.png" alt="Pomodoro trên notch"><br>
<b>Hẹn giờ, Pomodoro.</b> Chọn số phút hoặc bấm mốc có sẵn. Pomodoro: 4 phiên tập trung xen nghỉ, notch báo và
phát chuông mỗi lần đổi pha, đếm phiên trong ngày.
</td>
<td width="50%" valign="top">
<img src="docs/images/notch-pet.png" alt="Tab thú cưng trên notch"><br>
<b>Thú cưng.</b> Bốn loài pixel do zMac tự vẽ. No và Vui giảm dần theo giờ thật; chơi với nó để lên cấp.
Hoạt hình chạy bằng Core Animation nên không tốn CPU.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/images/clipboard.png" alt="Lịch sử clipboard" width="300"><br>
<b>Lịch sử clipboard.</b> <code>⌘⇧C</code>, gõ để tìm, <code>⌘1</code> đến <code>⌘9</code> để dán ngay.
Ghim những gì hay dùng; mật khẩu từ trình quản lý mật khẩu không bao giờ được lưu.
</td>
<td width="50%" valign="top">
<img src="docs/images/notch-volume.png" alt="Âm lượng hiện trên hai cánh notch"><br>
<b>Âm lượng, độ sáng.</b> Phím âm lượng và độ sáng hiện mức trên hai cánh notch thay cho HUD của macOS.
Phím độ sáng chỉnh màn đang có con trỏ, kể cả màn ngoài và TV (làm tối bằng phần mềm).
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/images/notch-lowbattery.png" alt="Thẻ cảnh báo pin yếu thả xuống từ notch"><br>
<b>Pin yếu.</b> Còn 20%, 10% và 5% thì notch thả xuống một thẻ nhắc; cắm sạc là thẻ tự đóng.
Mốc đầu tiên chọn được trong Cài đặt.
</td>
<td width="50%" valign="top"></td>
</tr>
</table>

<p align="center"><img src="docs/images/settings.jpg" width="760" alt="Cửa sổ Cài đặt của zMac"></p>

## Nhẹ đến đâu

Đo trên MacBook Air M4, macOS 26.7, bật cả 13 tính năng:

| | zMac |
|---|---|
| Bộ nhớ (phys footprint) lúc mở | **20 MB** |
| Sau vài phút rảnh | khoảng 37 MB (phần tăng chủ yếu là bộ đệm vẽ của macOS, có giới hạn) |
| CPU khi rảnh, kể cả lúc notch đang chạy hoạt hình | **0%** |
| Kích thước app | 5 MB (app, daemon pin, hook Claude, adapter đọc nhạc) |
| Tiến trình đọc nhạc đang phát (chỉ khi bật Notch) | khoảng 6 MB, 0% CPU |
| Liệt kê cửa sổ cho `⌥⇥` | 1,1 ms cho 9 cửa sổ từ 6 app |

Để so sánh, cùng máy, cùng lúc: AltTab dùng 307 MB, Maccy 295 MB, NotchNook 50 MB. So như vậy chưa hoàn toàn ngang nhau:
AltTab giữ sẵn ảnh chụp cửa sổ, Maccy giữ lịch sử của bạn.

**Vì sao nhẹ** (chi tiết ở [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)):

- Một tiến trình thay cho bảy, dùng chung runtime Swift, AppKit, SwiftUI.
- Chạy theo sự kiện của hệ thống (IOKit, CoreAudio, NSWorkspace, EventKit, kqueue), không timer lặp.
  Phím tắt đăng ký với hệ thống nên phím bạn gõ không đi qua zMac. Ngoại lệ duy nhất là một event tap chỉ nhận
  phím âm lượng và độ sáng, để hiện chúng trên notch. Tab Hệ thống là chỗ lấy số định kỳ (mỗi giây, khoảng 6 ms),
  và chỉ trong lúc tab đang mở.
- Module tắt thì không tồn tại; module không hợp máy tự ẩn (Mac không pin thì không có khoá sạc).
- Hoạt hình trên notch giao cho Core Animation, WindowServer tự chạy, app không vẽ lại từng khung hình.
- Cửa sổ, bảng, popover huỷ view khi đóng. Build riêng cho chip của máy, strip ký hiệu.

## Cài đặt

Bằng Homebrew, một lệnh là xong và mở được ngay (không cần bước 2 bên dưới):

```sh
brew install --cask kienhungpg/tap/zmac
```

Cập nhật sau này bằng `brew upgrade --cask zmac`. Hoặc cài tay:

1. Tải `zMac.dmg` ở [trang web](https://zmac.vercel.app/#install), kéo zMac vào Applications.
2. zMac chưa được Apple công chứng (notarize), nên lần đầu mở macOS sẽ chặn. Vào **Cài đặt hệ thống → Quyền riêng tư &
   Bảo mật**, kéo xuống và bấm **Vẫn mở**. Chỉ cần làm một lần.
3. Cấp quyền **Trợ năng** khi zMac hỏi.

Cần macOS 14 trở lên. Bản DMG build cho Apple Silicon; máy Intel tự build bằng `ZMAC_UNIVERSAL=1 ./build.sh`.
Có gì mới ở từng bản: [CHANGELOG.md](CHANGELOG.md).

## Quyền riêng tư

**Mặc định zMac không kết nối mạng**, không tài khoản, không gửi số liệu. Năm tính năng dùng mạng đều tắt sẵn:

| Tính năng | Gọi tới | Khi nào |
|---|---|---|
| Lời bài hát (Cài đặt → Notch, hoặc nút Bật dưới trình phát) | `lrclib.net` | Khi mở notch ở tab Nhạc, mỗi bài một lần (nhớ 30 bài gần nhất). Chỉ gửi tên bài, ca sĩ, album, độ dài |
| Hạn mức Claude trực tiếp (Cài đặt → Claude Code) | `api.anthropic.com` | Lúc mở app, mở notch và khi Claude làm xong một lượt, tối đa 2 phút một lần. Đọc token đăng nhập của Claude Code trong Keychain (macOS hỏi quyền) và chỉ gửi nó tới Anthropic; không bao giờ tự làm mới token |
| Ảnh bìa Spotify từ mạng (Cài đặt → Notch → Nhạc) | `i.scdn.co` (máy chủ ảnh của Spotify) | Khi Spotify đang phát mà macOS còn giữ trình phát khác, nên không có ảnh bìa. Mỗi bài tải một ảnh |
| TeamLink (Cài đặt → TeamLink) | Chỉ server bạn nhập (relay tự dựng trên Cloudflare) | Khi đã tạo hay vào team. Tin và file mã hoá trên máy trước khi gửi; server chỉ thấy ai online, ai gửi cho ai, kích thước và thời điểm. Khoá máy nằm trong Keychain |
| Tự cập nhật (Cài đặt → Chung) | `api.github.com`, `github.com` | Lúc mở app và khi máy thức dậy, tối đa mỗi ngày một lần. Chỉ cài bản có chữ ký Ed25519 đúng |

Mặc định hạn mức Claude được đọc từ file Claude Code tự lưu trên máy (`~/.claude.json`), không gọi mạng, không đọc
Keychain. Claude Code chỉ làm mới số này khi bạn xem mức dùng, nên số cũ hơn 30 phút hiện mờ trên notch.
Lịch và Lời nhắc đọc từ app của macOS qua EventKit, chỉ ghi khi bạn thêm bằng ô Thêm nhanh hay đánh dấu xong, không gửi đi đâu. Google Calendar: thêm tài khoản Google trong
Cài đặt hệ thống → Tài khoản internet (Cài đặt → Lịch có nút mở thẳng), macOS tự đồng bộ, zMac không đăng nhập hay gọi
mạng riêng. Chọn lịch nào hiện trong Cài đặt → Lịch.

| Quyền | Dùng cho | Bắt buộc |
|---|---|---|
| Trợ năng | Chuyển và chia cửa sổ, dán từ clipboard, nút phát nhạc, phím âm lượng và độ sáng trên notch | Có, cho các tính năng đó |
| Lịch | Tuần này và cuộc họp sắp tới trong notch; thêm sự kiện khi bạn gõ vào ô Thêm nhanh | Chỉ khi bạn bấm Cho phép |
| Lời nhắc | Lời nhắc trong ngày ở tab Lịch; thêm lời nhắc từ ô Thêm nhanh, đánh dấu xong khi bạn bấm | Chỉ khi bạn thêm lời nhắc lần đầu |
| Bluetooth | Pin AirPods, Beats, tai nghe Bluetooth đã ghép đôi; bật tắt Bluetooth, kết nối / ngắt thiết bị đã ghép đôi khi bạn bấm trong tab Điều khiển (không quét thiết bị mới) | Chỉ khi bạn bấm Cho phép trong Pin thiết bị hoặc tab Điều khiển |
| Vị trí | Tên các mạng Wi-Fi trong danh sách Wi-Fi của tab Điều khiển (macOS giấu tên mạng với app không có quyền này). zMac không đọc vị trí | Chỉ khi bạn bấm Cho phép trong danh sách Wi-Fi |
| Tự động hoá (Spotify, Nhạc) | Đọc bài đang phát và gửi lệnh phát / chuyển bài khi macOS còn giữ trình phát khác (ví dụ tab trình duyệt đã dừng) | Không. Từ chối thì notch chờ Spotify / Nhạc tự báo khi đổi bài |
| Ghi âm thanh hệ thống | Âm lượng từng app (macOS hỏi lần đầu bạn chỉnh) | Chỉ khi dùng |
| Ghi màn hình | Ảnh xem trước trong `⌥⇥` | Không |
| Mật khẩu admin, một lần | Cài daemon giới hạn sạc | Chỉ khi dùng giới hạn sạc |

<details>
<summary><b>Dữ liệu lưu ở đâu</b></summary>

- Cài đặt: `defaults read com.zmac.app`
- Lịch sử clipboard: `~/Library/Application Support/zMac/Clipboard/` (`history.json` và ảnh PNG)
- Chính sách sạc: `/Library/Application Support/zMac/battery-policy.json` (daemon ghi)
- Claude Code: socket `~/Library/Application Support/zMac/claude.sock` khi tính năng bật. Bấm Kết nối thì zMac thêm
  một hook vào `~/.claude/settings.json` (bản cũ ở `settings.json.zmac-backup`), Gỡ kết nối bỏ đúng hook đó. Đã kết nối
  thì zMac tự thêm lại hook khi nó bị cũ sau khi cập nhật hay bị công cụ khác xoá (tắt bằng "Tự kết nối lại").
  Hạn mức gần nhất lưu trong defaults (`claude.usage`).

</details>

## Build từ mã nguồn

Chỉ cần Command Line Tools (`xcode-select --install`), không cần Xcode.

```bash
git clone https://github.com/KienHungPG/zMac.git && cd zMac
./scripts/make-signing-cert.sh   # một lần: chứng chỉ ký cố định để macOS giữ quyền qua các lần build
./build.sh install               # build, cài /Applications/zMac.app rồi mở
```

<details>
<summary><b>Các lệnh khác</b></summary>

```bash
./build.sh                        # build release, đóng gói build/zMac.app
./build.sh run                    # build rồi mở bản trong build/
./scripts/test.sh                 # chạy test (swift-testing)
.build/debug/zMac --diagnose      # in thông tin phần cứng, màn hình, pin, âm thanh, nhạc, hạn mức Claude
.build/debug/zMac --render-ui DIR # vẽ các màn hình ra PNG (thêm --vi hoặc --en để chọn ngôn ngữ)
```

Không có chứng chỉ thì `build.sh` ký ad-hoc: app vẫn chạy, nhưng sau mỗi lần build macOS coi là app mới và bắt cấp lại quyền.
Kiến trúc, quy tắc tối ưu và API riêng của macOS mà zMac dùng: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

</details>

<details>
<summary><b>Khoá sạc: cài và gỡ</b></summary>

Cài trong Cài đặt → Pin → "Cài". Daemon `com.zmac.helper` nằm ở `/Library/PrivilegedHelperTools`, launchd giữ nó chạy.
Trên M4 nó dùng key SMC `CHTE` (chặn sạc) và `CHIE` (ngắt adapter để xả); M1 đời đầu dùng `CH0B`/`CH0C`.
Bấm "Gỡ" là daemon trả SMC về mặc định rồi tự xoá. Nếu cần gỡ tay:

```bash
sudo launchctl bootout system/com.zmac.helper
sudo /Library/PrivilegedHelperTools/com.zmac.helper restore
sudo rm -f /Library/PrivilegedHelperTools/com.zmac.helper /Library/LaunchDaemons/com.zmac.helper.plist
```

</details>

<details>
<summary><b>Phát hành bản cập nhật (cho người duy trì)</b></summary>

1. Một lần: `swift scripts/update-sign.swift genkey` tạo khoá bí mật ở `~/.zmac/update-key` (sao lưu nó, không commit)
   và ghi khoá công khai vào `Resources/update-public-key.txt` (commit file này; `build.sh` gắn nó vào app).
2. Tăng `CFBundleShortVersionString` / `CFBundleVersion` trong `Resources/Info.plist`, thêm mục mới vào `CHANGELOG.md`
   và `website/changelog.json` (trang web đọc file này cho mục Phiên bản).
3. `./scripts/make-release.sh`: build, DMG cho trang web, cask Homebrew `packaging/homebrew/zmac.rb`,
   `build/release/zMac-X.Y.Z.zip` và chữ ký `.zip.sig` (khi đã có khoá), ghi chú lấy từ CHANGELOG, rồi in lệnh
   `gh release create` để bạn tự chạy.
4. Chép `packaging/homebrew/zmac.rb` sang repo [KienHungPG/homebrew-tap](https://github.com/KienHungPG/homebrew-tap)
   (`Casks/zmac.rb`) và push. Cask tải `zMac.dmg` từ GitHub Release `vX.Y.Z`, nên release phải có đúng file DMG đó.

App chỉ nhận bản cập nhật ký bằng đúng khoá đó. Mất khoá bí mật thì bản đã cài không tự cập nhật được nữa
(người dùng phải tải lại bản mới từ trang web).

</details>

## Hạn chế đã biết

- Nhạc đang phát: từ macOS 15.4 app bên thứ ba không gọi thẳng MediaRemote được, nên Notch đọc qua
  [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). Nếu bản macOS sau chặn cả cách này, Notch lùi về
  Music và Spotify, không có ảnh bìa.
- `⌥⇥` với cửa sổ ở Space khác mà zMac chưa gặp lần nào (chưa mở `⌥⇥` lúc nó còn ở Space đang hiện): không có tiêu đề
  nếu chưa cấp quyền Ghi màn hình, và W / M không dùng được.
- Chưa có: màn hình ảo / mở khoá HiDPI cho màn 1440p (như BetterDisplay), âm lượng tổng cho loa HDMI, EQ từng app.

## Góp ý và báo lỗi

Gặp lỗi hay muốn thêm tính năng: mở một [issue](https://github.com/KienHungPG/zMac/issues). Khi báo lỗi, dán kèm kết quả
của `zMac --diagnose` (chạy `/Applications/zMac.app/Contents/MacOS/zMac --diagnose` trong Terminal) sẽ giúp tìm ra nhanh hơn.
Pull request luôn được chào đón; đọc [CLAUDE.md](CLAUDE.md) và [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) trước khi sửa.

## Cảm ơn

- [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD 3-Clause): đọc nhạc đang phát, nhúng nguyên mã ở `Vendor/MediaRemoteAdapter`.
- [lrclib.net](https://lrclib.net): kho lời bài hát miễn phí.
- [HyperMac](https://github.com/mrgoose000000-gif/HyperMac) (GPL-3.0): tham khảo cách dùng các key SMC, không chép code.
- [yabai](https://github.com/koekeishiya/yabai) (MIT): cách đưa đúng một cửa sổ lên trước bằng SkyLight.
- [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) (MIT): cách hiện cửa sổ trên màn hình khoá bằng một Space SkyLight riêng, không chép code.
- [MonitorControl](https://github.com/MonitorControl/MonitorControl) (MIT): định dạng gói DDC/CI trên Apple Silicon.

## Giấy phép

[MIT](LICENSE) © KienHungPG. Miễn phí: ai cũng được dùng, sửa và phân phối lại, chỉ cần giữ dòng bản quyền.
