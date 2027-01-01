# Enpass Companion (prototype)

Ứng dụng macOS đi kèm `enpass-cli`: xem, sửa và điền mật khẩu từ vault Enpass ở bất kỳ
ô nhập nào, và đồng bộ vault qua WebDAV. App di động vẫn là của Enpass. Đây không phải sản phẩm của Enpass.

| Làm được | Chưa làm được |
| --- | --- |
| Mọi loại mục, mọi trường, ghi chú, lịch sử giá trị | Tệp đính kèm |
| Mã OTP (xem, điền, chép, thêm từ ảnh QR) | |
| Biết mục nào có passkey (website, tài khoản, ngày tạo), xóa riêng từng passkey | |
| Tạo, sửa, thùng rác, xóa vĩnh viễn, thư mục, yêu thích | |
| Tạo vault, lấy vault từ WebDAV, đồng bộ qua WebDAV với Enpass | Đồng bộ iCloud, Google Drive, tệp đính kèm, nhiều vault cùng lúc |
| Icon, tìm kiếm, lọc theo loại, mật khẩu trùng | Nhập/xuất |
| Extension Chrome: điền, hỏi lưu và cập nhật tài khoản, gợi ý mật khẩu mạnh, tạo và đăng nhập bằng passkey, kể cả trong ô nhập và trang nhúng | |
| AutoFill của macOS (Safari, app khác): mật khẩu, mã OTP. Cần tài khoản Apple Developer trả phí, **chưa chạy thử** | Passkey qua AutoFill |
| Tạo mật khẩu | Đánh giá độ mạnh, kiểm tra lộ mật khẩu |

## Build và cài

Cần macOS 26 trở lên, Go và Command Line Tools (không cần Xcode).

```shell
./macos/build-app.sh --install   # cài vào /Applications
open /Applications/EnpassCompanion.app
```

macOS gắn quyền Accessibility với chữ ký của app. Script dùng chứng chỉ code signing đầu
tiên tìm thấy (đổi bằng `CODESIGN_IDENTITY`); nếu không có chứng chỉ nào thì ký ad-hoc và
phải cấp lại quyền sau mỗi lần build.

Icon vẽ bằng `swift make-icon.swift` (chạy trong `macos/`).

## Enpass và giá trị NULL

Khi đồng bộ, Enpass đọc các cột chữ mà không kiểm tra NULL, gặp NULL là crash (thấy ở 6.12.8 trên macOS, cột
`custom_icon.extra`). Dòng cũ có NULL vẫn yên vì Enpass chỉ đọc dòng vừa đổi, nên đừng chép nguyên một dòng mẫu.
`completeRows` trong `pkg/enpass/complete.go` lấp ô trống ở mọi dòng vừa ghi; thêm bảng hay cột mới thì thêm vào
`textColumns`. `RepairPictures` sửa hình do bản 0.6.0 ghi, chạy lúc mở khóa.

## Lần chạy đầu

Máy chưa từng mở vault bằng app này thì cửa sổ chính hiện hướng dẫn (`Welcome.swift`, thứ tự bước ở `WelcomeStep`):

1. **Đã dùng Enpass trên máy này chưa?**
2. **Tạo vault**: tạo ngay trong app, lấy vault có sẵn từ WebDAV, hoặc dùng chung với Enpass (link tới Mac App Store,
   nút mở Enpass). Cứ 1,5 giây app xem hai file của vault đã có chưa (chỉ xem có file, không đọc, nên macOS chưa hỏi
   quyền) và tự sang bước sau.
3. **Cấp quyền**, như phần dưới.
4. **Mở khóa** bằng master password.
5. **Tùy chọn**: quyền Accessibility và extension trình duyệt.

Bỏ qua được ở mọi bước. Xem lại bằng *Chưa có vault? Xem hướng dẫn* ở màn hình khóa, hoặc nút *Hướng dẫn* trong
Cài đặt khi app không thấy vault. **Chưa thử** trọn luồng với một bản Enpass mới cài.

Các quyền cũng có ở trang **Quyền macOS** trong Cài đặt:

1. Bấm *Cấp đủ quyền*. App đi lần lượt từng quyền còn thiếu và tự sang bước tiếp khi quyền đã bật:
   - **Đọc vault Enpass**: macOS hỏi cho phép đọc dữ liệu của app khác. Vault ở chỗ khác thì bấm
     *Chọn thư mục vault…*.
   - **Full Disk Access**, chỉ khi macOS chặn đọc vault: app mở đúng trang System Settings và hiện một bảng nhỏ,
     kéo icon trong bảng vào danh sách. macOS có thể đòi mở lại app; mở lại xong app làm tiếp. Quyền này cho app
     đọc mọi file của bạn.
   - **Accessibility**: bật EnpassCompanion trong trang vừa mở. Quyền này dùng để gõ vào ô đang chọn và đọc địa
     chỉ trang đang mở.
2. Nhập master password.

macOS bắt buộc bạn tự bật các công tắc này, app không bật thay được. Thiếu quyền lúc đang dùng thì app mở lại
đúng bảng hướng dẫn đó.

Vault của bản Enpass cài từ App Store nằm trong thư mục riêng của app đó, nên hay bị chặn (`operation not
permitted`). Nếu máy còn một bản vault cũ ở `~/Documents/Enpass`, đừng trỏ app vào đó: Enpass không đồng bộ bản ấy.

## Giao diện

Theo kiểu Liquid Glass của macOS 26.

- **Cửa sổ chính**: ba cột (ô lọc và thư mục, danh sách mục, chi tiết), thanh công cụ và ô
  tìm kiếm của hệ thống. Đóng cửa sổ thì app rời Dock và nằm lại trên menu bar.
- **Cửa sổ Cài đặt** (⌘,): thanh bên gồm *Chung*, *Quyền macOS*, *Vault và sao lưu*, *Khóa và bảo mật*, *Đồng bộ*,
  *Điền và phím tắt*, *Trình duyệt*, *Agent*, *Giới thiệu*. Trang có việc cần bạn làm hiện dấu chấm than màu cam.
- **Panel nhanh** (phím tắt): tìm, xem trước mục đang chọn và điền vào ô đang chọn.

## Tìm và sắp xếp

Ô tìm (cả panel lẫn cửa sổ chính) đọc tên mục, tài khoản, địa chỉ, tên thư mục, ghi chú và
các trường không bí mật. Gõ không dấu vẫn khớp. Mục khớp ngay ở tên, tài khoản hay địa chỉ
đứng trước mục chỉ khớp trong ghi chú. Mật khẩu, mã OTP, PIN và trường đánh dấu nhạy cảm
không được tìm.

Cửa sổ chính có nút **Sắp xếp**: tên, ngày sửa, ngày tạo, dùng gần đây, dùng nhiều nhất, và
đảo ngược thứ tự. Mục trùng ngày thì mục tạo sau đứng trước. Đang tìm cũng xếp theo lựa chọn này;
riêng *Tên* thì mục khớp nhất đứng đầu. Số lần điền/chép trong app này được lưu
ở `~/Library/Application Support/EnpassCompanion/usage.json` (chỉ có mã mục, không có tên),
không ghi vào vault.

## Passkey

Mục có passkey mang biểu tượng chìa khóa hình người trong danh sách, có bộ lọc **Có passkey** ở cửa sổ chính.

Trong trình duyệt có extension từ bản 0.5.0:

- **Tạo**: khi trang xin tạo passkey, app hỏi lưu vào mục nào hoặc tạo mục mới.
- **Đăng nhập**: khi trang xin passkey và vault có passkey của trang đó, app hỏi rồi mới ký. Vault đang khóa thì app nhắc mở
  khóa trước.
- **Trong ô nhập** (extension từ 0.5.3): trang chờ passkey kiểu tự điền (conditional UI) thì passkey hiện đầu danh sách dưới ô đăng
  nhập. Chọn xong app xác nhận một lần: Touch ID nếu có, không thì hộp thoại. Gợi ý của trình
  duyệt vẫn chạy song song. Menu chỉ có ở trang trên thanh địa chỉ, không có trong khung nhúng của trang khác.
- **Trang nhúng** (extension từ 0.5.3): khung khác tên miền phải được trang ngoài cho phép (`allow="publickey-credentials-get"`) và
  bạn đã bấm vào khung. Hộp thoại ghi tên trang ngoài; trang nhận được `crossOrigin` và `topOrigin`. App cũ hơn thì từ chối.
- **Cập nhật** (extension từ 0.5.3): trang báo passkey không còn dùng được hoặc tài khoản đã đổi tên (`signalUnknownCredential`,
  `signalAllAcceptedCredentials`, `signalCurrentUserDetails`) thì app hỏi rồi mới xóa hay đổi tên. Chọn giữ lại thì không hỏi lại
  đến khi mở lại app. Vault đang khóa thì bỏ qua. Trang không biết kết quả.
- **Tạo lại** cho tài khoản đã có passkey: passkey cũ được giữ, vì trang có thể chưa lưu xong cái mới. Khi đăng nhập, các passkey
  trùng tên hiện kèm ngày tạo; xóa cái cũ ở cửa sổ chính hoặc khi trang báo.
- *Dùng cách khác* trả yêu cầu về cho trình duyệt (khóa bảo mật, điện thoại, iCloud Keychain).

Khóa riêng không rời helper: trình duyệt chỉ nhận chữ ký. App tự dựng dữ liệu cần ký từ địa chỉ mà trình duyệt báo, và chỉ nhận
tên miền của chính trang đó. Trang cần xác minh người dùng: máy
có Touch ID thì chạm vân tay; máy không có thì vault đang mở cùng với xác nhận trong app được tính là đã xác minh, không hỏi thêm
mật khẩu macOS. Vì vậy trên máy không có Touch ID, đừng để vault mở khi rời máy.

Nút thùng rác cạnh passkey ở cửa sổ chính chỉ xóa passkey đó trong vault; trên trang thì phải tự xóa.

Chưa có: thuật toán khác ES256, PRF, passkey dùng chung
giữa nhiều tên miền (related origins), ghi lại lần dùng cuối khi đăng nhập.

Enpass không công bố cách lưu passkey. Định dạng ở đây khớp với một passkey do Enpass 6.12.8 trên macOS tạo. **Chưa kiểm
chứng**: Enpass và điện thoại dùng được passkey do app này tạo, và trang web nhận passkey do Enpass tạo khi app này ký. Nên thử ở
`webauthn.io` trước, và giữ một cách đăng nhập khác cho tài khoản quan trọng.

Kết quả trả cho trang phải ghi đè được như object thường: GitHub gán `toJSON` riêng lên đó, thuộc tính chỉ đọc làm trang báo
"Authentication failed" dù chữ ký đúng.

Nút **Chép định dạng lưu passkey** ở phần chi tiết của mục chép kiểu dữ liệu, độ dài và cách mã hóa của từng cột, để đối chiếu khi
Enpass đổi cách lưu. Không có khóa, website hay tài khoản trong đó.

Nếu extension của Enpass cũng bật, hai bên cùng nhận yêu cầu passkey; hãy tắt một bên.

## Icon website

Thứ tự tìm: ảnh tùy chỉnh trong vault, ảnh app Enpass đã lưu trên máy (khớp cả tên miền
gốc và subdomain), bộ icon đi kèm Enpass, rồi **tải thẳng từ chính website**.

Việc tải bật sẵn. Chỉ dùng HTTPS, không qua dịch vụ trung gian và không gửi dữ liệu nào
trong vault, nhưng website (và mạng đang dùng) thấy máy này có truy cập nó. Tắt ở
**Cài đặt → Chung → Icon website**; cũng ở đó có số mục đã có icon và nút *Tải lại*.

Icon tải về được lưu không mã hóa trong `~/Library/Application Support/EnpassCompanion/icons/`
(tên file là hash của tên miền). Người đọc được thư mục này có thể suy ra bạn dùng trang nào.

## Sửa vault

Đọc kỹ trước khi sửa mục thật:

- Trước **mỗi lần ghi**, vault được sao lưu vào
  `~/Library/Application Support/EnpassCompanion/backups/` (giữ 30 bản gần nhất). Không sao
  lưu được thì không ghi.
- Chỉ trường bạn thay đổi bị ghi lại. Khóa của mục được giữ nguyên, giá trị cũ vào lịch sử,
  xóa thì để lại dấu (tombstone) cho đồng bộ.
- **Chưa kiểm chứng** app Enpass đọc và đồng bộ đúng dữ liệu do app này ghi. Thử trên một mục
  không quan trọng rồi mở Enpass kiểm tra trên máy này và một thiết bị khác.

Khôi phục: thoát cả app này lẫn Enpass, chép `vault.enpassdb` và `vault.json` từ một bản sao
lưu về thư mục vault.

### Đổi icon

Bấm vào icon của mục, hoặc bấm chuột phải → **Đổi icon…**. Có bốn nguồn:

- **Website**: icon của một trang lưu trong mục.
- **Có sẵn**: bộ icon của Enpass, đọc từ dữ liệu app Enpass trên máy.
- **Trong vault**: ảnh riêng đang dùng cho mục khác.
- **Tải lên**: chọn, kéo thả hoặc dán ảnh. Nên dùng ảnh vuông từ 256 × 256 px; app tự thu về tối đa 256 × 256 và bỏ metadata.
  Cần có sẵn một mục được gắn ảnh trong app Enpass, vì cách đánh dấu được chép từ đó.

**Tự động** trả về icon website, không có thì theo loại mục. Icon chỉ được ghi khi bấm Lưu. **Chưa kiểm chứng** Enpass trên các
thiết bị hiện đúng icon do app ghi.

### Thao tác trên nhiều mục

Giữ ⌘ hoặc ⇧ để chọn nhiều mục, rồi bấm chuột phải: yêu thích, thêm vào thư mục, bỏ vào thùng rác. Phím ⌫ cũng bỏ vào thùng rác. Mỗi
thao tác là một lần ghi và một bản sao lưu, được hết hoặc không đổi gì. **Thùng rác** nằm gần đầu cột bên trái; chọn mục trong đó để
khôi phục.

### Gộp hai mục

Dùng khi một tài khoản bị tách làm hai, ví dụ passkey nằm riêng khỏi mật khẩu. Bấm chuột phải vào mục → **Gộp với** (app gợi ý mục cùng
trang hoặc cùng tên), hoặc chọn đúng hai mục rồi bấm **Gộp…**. App hỏi giữ mục nào; mặc định là mục có mật khẩu.

- Mục giữ lại không mất gì: giữ tên, icon, mật khẩu, tài khoản; nhận thêm passkey, OTP, trường còn thiếu, ghi chú, thư mục, yêu thích.
  Giá trị khác nhau được thêm thành trường riêng có tên mục kia, ví dụ *Password (GitHub cũ)*.
- Mục kia vào thùng rác nguyên vẹn, khôi phục được; lịch sử mật khẩu của nó không chuyển sang.
- Passkey được mã hóa lại theo mục mới và đọc lại để kiểm tra trước khi lưu; lỗi ở đâu thì không đổi gì. Trang web không cần làm gì thêm.
- Mục có tệp đính kèm không gộp đi được, chỉ làm mục giữ lại.
- **Chưa kiểm chứng** Enpass trên các thiết bị dùng được passkey sau khi gộp.

## Phím

| Phím | Việc |
| --- | --- |
| ⌥⌘\\ | Mở hoặc đóng panel |
| ↩ | Điền mật khẩu (trên trang web: vào ô mật khẩu, dù con trỏ ở ô khác) |
| ⌘↩ | Điền tài khoản và mật khẩu (ngoài trang web: gõ tài khoản, Tab, mật khẩu) |
| ⌥↩ | Điền tài khoản |
| ⌘C hoặc ⌃C | Sao chép mật khẩu, tự xóa (mặc định 30 giây) |
| ⌘T | Điền mã OTP |
| ⇧⌘C | Sao chép mã OTP |
| ⌘E | Sửa mục đang chọn |
| ⌘K hoặc ⌘F | Vào ô tìm kiếm của cửa sổ chính (không đổi được) |

⌘C và ⇧⌘C cũng dùng được ở cửa sổ chính cho mục đang chọn; nếu đang bôi đen chữ thì ⌘C chép
đoạn chữ đó. Chép xong có thông báo ngắn gần đáy màn hình (chép gì, của mục nào, bao lâu thì tự
xóa). Không chép được, ví dụ mục không có mật khẩu, thì có tiếng báo hoặc thông báo kèm lý do, và panel vẫn mở.

Đây là phím mặc định. Đổi từng phím trong **Cài đặt → Điền và phím tắt**: bấm vào phím hiện tại rồi bấm
tổ hợp mới (esc để hủy). Nút mũi tên đưa một phím về mặc định, *Khôi phục tất cả* đưa về hết.

- Phím trong app cần có ⌘ hoặc ⌃ (hoặc là phím F1–F12); riêng các phím điền dùng được ↩. Phím
  mở panel dùng được cả ⌥.
- App từ chối tổ hợp đang dùng cho việc khác và các phím chuẩn như ⌘V, ⌘Q, ⌘S.
- Đổi phím sao chép mật khẩu thì ⌘C chỉ còn chép đoạn chữ đang bôi đen.

## Đồng bộ

App gộp vault với bản trên WebDAV, đúng chỗ Enpass đặt: `<địa chỉ>/Enpass/vault.enpassdbsync`. Không cần app Enpass trên máy.

1. **Cài đặt → Đồng bộ → WebDAV**: điền địa chỉ, tài khoản, mật khẩu như trong Enpass. Chỉ nhận `https://`.
2. App chỉ xem trước: số mục nhận về, gửi lên, bị xóa. Chưa có vault ở đó thì app nói sẽ đưa vault này lên. Đồng ý thì
   mới ghi và bật tự động (lúc mở khóa, sau khi sửa, và mỗi 5 phút khi vault đang mở).

Mỗi vault cần một địa chỉ riêng (ví dụ `https://dav.example.com/vault-2`), thư mục đó phải có sẵn trên máy chủ. Mật khẩu WebDAV
được mã hóa bằng khóa suy ra từ vault (`seal_remote`), nên chỉ dùng được khi vault mở; đổi vault hay đổi master password
thì phải kết nối lại. Bản đưa lên lần đầu không kèm `vault_info` (mật khẩu các vault khác mà Enpass giữ) và tùy chọn của máy.

Cũng chọn được file `vault.enpassdbsync` trong một thư mục cloud hiện trên máy (*Chọn file…*).

### Vault của riêng app

**Cài đặt → Vault → Tạo vault mới…** hoặc **Lấy từ WebDAV…**. Vault nằm ở
`~/Library/Application Support/EnpassCompanion/Vaults/vault-N`; vault cũ không bị đụng tới, bấm *Về mặc định* để quay lại.
CLI không tự tìm thấy vault này, phải dùng `-vault`.

Cách gộp: mỗi mục, trường và thư mục mang thời điểm sửa, bản mới hơn thắng. Cùng một trường sửa ở hai
nơi thì bản cũ hơn bị thay. Xóa vĩnh viễn luôn thắng. Trước khi ghi, cả hai bên được sao lưu vào
`backups/` và `backups/cloud/`. App dừng lại và không ghi gì khi file chưa tải xong, thuộc vault khác,
khác mật khẩu hoặc khác phiên bản, và hỏi lại khi có hơn 5 mục bị xóa.

- **Chưa kiểm chứng** với Enpass trên thiết bị khác. Enpass không công bố quy tắc gộp của họ.
- **iCloud và Google Drive của Enpass không làm được**: Enpass giữ vault trong vùng ẩn của riêng nó (CloudKit, `appDataFolder`),
  không hiện thành file.
- **Chưa kiểm chứng** việc mở vault do app tạo bằng Enpass. Cấu trúc được so với vault do Enpass 6 tạo (`TestCreateMatchesEnpass`).
- Tệp đính kèm không được chuyển. Đổi master password vẫn làm bằng Enpass.

## Trình duyệt

![Chọn tài khoản ngay trong ô đăng nhập](../store/images/1-fill.png)

Extension trong thư mục `extension/` (Chrome, Arc, Dia, Brave, Edge) điền thẳng vào trang:

1. Cài [*Companion for Enpass* từ Chrome Web Store](https://chromewebstore.google.com/detail/companion-for-enpass/fopjonnicgpcfcadmknnkapkkakegfpp).
2. Trang **kết nối** tự mở. Nó mở app, nhắc mở khóa vault, rồi xin mã; app hiện mã 6 số ở góc màn hình.
3. Gõ mã đó vào trang kết nối. Xong thì trang tự đóng.

Khi chưa kết nối, bấm nút trên thanh công cụ hoặc *Kết nối…* trong ô đăng nhập cũng mở trang này. Cần extension
từ bản 0.4.0; bản cũ hơn vẫn dùng hộp thoại *Cho phép* của app.

Lúc khởi động, app tự ghi file cấu hình để các trình duyệt có trên máy tìm được nó, trừ trình duyệt bạn đã bấm
*Ngắt* ở **Cài đặt → Trình duyệt** và trình duyệt đang nối với một bản app khác. File này không cho quyền gì, phải
gõ đúng mã mới lấy được mật khẩu. Trình duyệt vẫn không tìm thấy app thì trang kết nối mở app qua địa chỉ
`enpass-companion://connect`; trình duyệt đã ngắt chỉ được nối lại khi bạn đồng ý.

Muốn chạy bản trong mã nguồn thì bấm *Hiện thư mục extension*, mở `chrome://extensions`, bật *Developer mode* rồi
kéo thư mục vào trang đó; sau khi cập nhật app, extension này tự tải lại khi bạn bấm nút của nó (bấm lần nữa để
mở), hoặc bấm nút tải lại ở trang đó. App nhận cả hai bản, nhưng chỉ nên bật một bản trong mỗi trình duyệt.

Cách dùng:

- **Trong ô đăng nhập**: bấm vào ô thì danh sách tài khoản của trang hiện ngay dưới ô. Chọn bằng chuột
  hoặc ↑ ↓ ↩, Esc để đóng. Vault đang khóa thì danh sách có nút *Mở khóa*.
- **Không thấy đúng tài khoản**: gõ vào ô *Tìm trong vault* ở đầu danh sách (trang chưa có mục nào thì bấm biểu
  tượng trong ô đăng nhập để mở). Chọn mục của trang khác thì phải xác nhận địa chỉ trang; app thêm địa chỉ đó
  vào mục rồi điền, lần sau mục tự hiện. Địa chỉ cũ được giữ, gỡ địa chỉ thêm nhầm bằng cách sửa mục trong app.
- **⇧⌘L** (đổi ở `chrome://extensions/shortcuts`): điền ngay khi chỉ có một mục khớp đúng trang.
- **Nút trên thanh công cụ**: xem các mục của trang, tìm trong cả vault, điền, hoặc chép tài khoản, mật khẩu, mã OTP.
- **Lưu tài khoản**: đăng nhập, đăng ký hoặc đổi mật khẩu xong, extension hỏi *Lưu* hay *Cập nhật* khi mật
  khẩu khác với vault. Chọn được mục cần cập nhật, sửa tên và tài khoản trước khi lưu. Trang còn đòi mật khẩu
  (đăng nhập sai) thì không hỏi: gõ lại đúng rồi vào được mới hỏi. Bấm “con mắt” hiện mật khẩu vẫn nhận ra. Gõ tên tài
  khoản khác với tên đã lưu thì chọn mục cần cập nhật ở ô *Lưu vào*; mục chưa ghi tài khoản được đề nghị cập nhật luôn. *Không hỏi nữa* (cho riêng trang đó) bật lại được trong nút trên thanh công cụ.
  Vault đang khóa thì nút thành *Mở khóa và lưu*: mở khóa xong app so với vault rồi lưu luôn, chỉ hỏi lại khi
  có nhiều mục để chọn.
- **Mật khẩu mạnh**: bấm vào ô mật khẩu mới của form đăng ký hoặc đổi mật khẩu để dùng mật khẩu app tạo ra
  (độ dài và ký hiệu theo cài đặt trong app). Vẫn phải bấm *Lưu* sau khi gửi form.
- **Thay trình quản lý mật khẩu của trình duyệt**: công tắc ở cuối cửa sổ đó. Bật thì trình duyệt thôi
  hỏi lưu mật khẩu; tắt hoặc gỡ extension thì cài đặt cũ trở lại. Mật khẩu đã lưu sẵn trong trình duyệt không bị xóa và vẫn có thể được trình duyệt gợi ý.

Sau khi điền mật khẩu, mã OTP của mục đó được chép vào clipboard (tắt được trong **Cài đặt → Điền và phím tắt**). Form đăng ký
và ô đặt mật khẩu mới không bao giờ bị điền. Nếu thấy hai danh sách, hãy tắt extension của Enpass.

An toàn:

- App tự so địa chỉ trang với địa chỉ đã lưu, và chỉ đưa đúng trường mà trang đang hỏi. Mục của trang khác
  chỉ được điền sau khi bạn xác nhận thêm trang vào mục. Kết quả tìm chỉ có tên, tài khoản và tên miền. Trang `http://`
  chỉ được điền khi mục lưu đúng địa chỉ `http://` đó, hoặc là localhost.
- Dưới tên miền dùng chung (`github.io`, `vercel.app`, `amazonaws.com`…) phải trùng khít tên máy. Danh
  sách này có sẵn trong app, không phải Public Suffix List đầy đủ.
- Extension chạy trên mọi trang để nhận ra ô đăng nhập. Khi bạn bấm vào ô đó, nó gửi địa chỉ trang cho app
  trên máy, không gửi đi đâu khác. Iframe của website khác không được điền.
- Danh sách nằm trong khung riêng của extension: trang web không đọc được tên tài khoản. Cú bấm chỉ được
  nhận khi Chrome xác nhận danh sách không bị che hay làm mờ. Khi chép từ nút trên thanh công cụ, app tự
  chép, trình duyệt không nhận mật khẩu.
- Khi bạn gửi form, extension chuyển mật khẩu vừa nhập cho app để so với vault. App giữ tạm trong bộ nhớ tối đa
  10 phút, trình duyệt chỉ giữ số hiệu, và chỉ ghi vault khi bạn bấm *Lưu* hoặc *Cập nhật*. Trình duyệt
  chưa được cho phép, hoặc app không chạy, thì không hỏi lưu.
- Mã kết nối chỉ hiện trên màn hình, không gửi cho extension. Mã dùng một lần, hết hạn sau 2 phút hoặc sau 5 lần
  sai, và chỉ đúng với trình duyệt đã xin. Vault phải đang mở.
- App chỉ nhận yêu cầu từ helper của chính nó, do trình duyệt đã được phép khởi chạy. Mỗi lần điền
  được ghi vào nhật ký; ngắt quyền ở **Cài đặt → Agent → Quyền đã cấp riêng**.

## Raycast

Extension trong `raycast/` thay cho panel nhanh nếu bạn quen dùng Raycast. Cần Raycast 2. Nạp một lần:

```shell
cd raycast && npm install && npm run dev   # thấy "built extension successfully" thì Ctrl-C, lệnh vẫn ở lại Raycast
```

| Lệnh | Enter | Phím khác |
| --- | --- | --- |
| **Điền mật khẩu** | Đăng nhập | ⌘↵ tài khoản và mật khẩu, ⌘T mã OTP, ⌘U tài khoản |
| **Điền mã OTP** (chỉ mục có OTP) | Điền mã OTP | ⌘↵ đăng nhập, ⌘U tài khoản |

*Đăng nhập* tự tìm ô trên trang web và điền ô nào có: cả tài khoản và mật khẩu, hoặc chỉ một ô nếu trang chia hai bước. Không cần
đặt con trỏ trước. Ngoài trang web, nó gõ mật khẩu vào ô đang chọn. Không thấy ô đăng nhập thì app không gõ gì và báo lý do.
Chrome và các trình duyệt cùng nhân chỉ cho app đọc ô khoảng 2 giây sau lần hỏi đầu tiên, nên lần điền đầu sau khi mở trình duyệt có thể chậm.

Sao chép: ⌘⇧C mật khẩu, ⌘⇧T mã OTP, ⌘⇧U tài khoản. Đặt phím tắt cho từng lệnh trong Raycast Settings → Extensions.
Điền mật khẩu xong, app tự chép mã OTP nếu chính mục đó có OTP (tắt được trong **Cài đặt → Điền và phím tắt**).
Tìm và xếp hạng giống panel nhanh: gõ không dấu được, mục của trang hoặc app đang mở đứng đầu.

- Lần đầu app hỏi có cho phép Raycast không; ngắt ở **Cài đặt → Agent → Quyền đã cấp riêng**. Mỗi lần điền hay chép được ghi vào nhật ký.
- Raycast chỉ nhận tên mục, tài khoản, tên miền, icon và mục có OTP hay không. App tự gõ và tự chép, không gửi mật khẩu hay mã OTP qua Raycast.
- App chỉ trả lời tiến trình có chữ ký của Raycast (`com.raycast.node`) do chính Raycast mở. Mọi extension trong Raycast chạy
  chung tiến trình đó, nên quyền này là của cả Raycast: extension khác cũng có thể tìm tên mục hoặc bảo app điền, chép.
- Raycast 2 có thể vẫn là app phía trước sau khi cửa sổ đóng. App đưa ô cũ trở lại bằng quyền Accessibility và chỉ gõ khi
  ô đó đã có bàn phím; quá 3 giây thì thôi và kêu bíp.

## AutoFill của macOS

> **Chưa chạy thử trên macOS thật.** Mới kiểm tra bằng test và bước đóng gói. Chưa có profile thì
> `build-app.sh` tạo app như trước, không có phần này.

Để app hiện trong mục *AutoFill from* của System Settings, Apple yêu cầu chữ ký kèm provisioning profile có
quyền *AutoFill Credential Provider*. Chỉ Apple Developer Program (trả phí) có quyền này; ký bằng chứng chỉ tự
tạo thì macOS không cho app chạy.

Chuẩn bị ở [developer.apple.com/account](https://developer.apple.com/account/resources):

1. **Certificates**: tạo chứng chỉ *Developer ID Application* (hoặc *Apple Development*) và cài vào Keychain.
2. **Identifiers**: tạo hai App ID (macOS, loại explicit), đều bật *AutoFill Credential Provider*:
   `com.github.leolionart.enpass-companion` và `com.github.leolionart.enpass-companion.autofill`.
3. **Profiles**: tạo cho mỗi App ID một profile macOS cùng loại với chứng chỉ. Loại *Development* cần
   đăng ký máy này ở **Devices**.
4. Chép hai file vào `macos/profiles/` (đã gitignore) với tên `app.provisionprofile` và
   `autofill.provisionprofile`, rồi chạy `./macos/build-app.sh --install`.
5. Mở khóa vault, vào **Cài đặt → Trình duyệt → AutoFill của macOS** và bấm *Bật…*.

Script kiểm tra hai profile và chạy thử bản mới trước khi thay app đã cài. Đổi chữ ký thì phải cấp lại
quyền Accessibility và Full Disk Access.

Cách hoạt động:

- Extension chạy trong sandbox, không đọc vault. Nó hỏi app qua socket trong thư mục chung của hai bên; app
  chỉ trả lời chương trình mang đúng mã extension và cùng Team ID. Mỗi lần điền được ghi vào nhật ký.
- Khi bật, macOS giữ tên website và tài khoản của các mục (không có mật khẩu, mã OTP) để gợi ý dưới ô nhập,
  **cả lúc vault đang khóa**. Tắt trong System Settings để ngừng.
- Vault đang khóa hoặc app chưa chạy thì cửa sổ AutoFill có nút mở khóa, mở app.
- Ô tìm trong cửa sổ AutoFill tìm cả vault. Mục không lưu cho nơi đang hỏi chỉ được điền sau khi bạn xem địa
  chỉ và bấm *Vẫn điền*.
- Khi bạn bấm vào gợi ý, macOS quyết định gợi ý nào khớp với trang; app chỉ biết địa chỉ đã lưu của gợi ý đó.
- Passkey ngoài trình duyệt vẫn dùng Enpass, nên hãy để AutoFill của Enpass bật. macOS chưa mở API lưu mật khẩu mới và tạo mật
  khẩu mạnh qua AutoFill cho app ngoài (hiện chỉ có trên iOS).

## Script và agent

**Một lệnh cùng app.** Cài app thì có luôn `enpass-cli` (liên kết tới helper trong app), nâng app là lệnh nâng theo.
Khi app đang chạy, `get`, `pass`, `list`, `search`, `create`, `edit`, `trash` và `sync` đi qua app: mở khóa app một lần
là đủ, app vẫn hỏi trước khi đưa cho agent, và sửa hay xóa thì lần nào cũng hỏi. Qua app, `edit` chỉ đổi được
`-password`, `-url`, `-notes` và cần đúng tên mục. Muốn làm thẳng trên vault thì cho `-vault`, master password, PIN
hoặc đặt `ENPASS_NO_APP=1`. Nếu đã cài `enpass-cli` bằng Homebrew thì app không đè lên; gỡ bằng
`brew uninstall enpass-cli`.

`build-app.sh --install` tạo lệnh `enpass-agent` (liên kết tới helper trong app) ở
`/opt/homebrew/bin` hoặc `/usr/local/bin` nếu tên đó còn trống. Bản `enpass-cli` cài từ nơi khác
có thể không có lệnh `request`.

```shell
enpass-agent request "service/account"
enpass-agent -field totp request "service/account"
```

App hiện hộp thoại ghi tên agent, tên mục và chuỗi chương trình đang xin:

| Nút | Ý nghĩa |
| --- | --- |
| **Từ chối** (mặc định) | Không đưa |
| Cho phép, chọn *Chỉ lần này* (chọn sẵn) | Đưa đúng lần này |
| Cho phép, chọn *Luôn cho phép mục này* | Agent đó lấy mục này không hỏi nữa |
| Cho phép, chọn *Luôn cho phép mọi mục* | Agent đó lấy bất kỳ mục nào theo tên không hỏi nữa |

Quyền "luôn" giữ qua khóa vault và khởi động lại, ở mọi thư mục, đến khi bạn bấm **Ngắt**
trong **Cài đặt → Agent → Quyền đã cấp riêng**. Cấp "mọi mục" nghĩa là mọi phiên của agent đó trên
máy đọc được cả vault (nếu biết tên mục) mà bạn không được hỏi.

Quyền gắn với chương trình của agent, không chỉ với tên: chữ ký code (ví dụ Claude Code của
Anthropic) hoặc đường dẫn script mà node/python chạy, nên chương trình khác mượn tên sẽ bị hỏi
lại. Lệnh chạy không qua agent nào (shell thường) chỉ được cấp từng lần. File
`grants.json` được niêm bằng khóa của vault đang mở: sửa tay file này thì mọi quyền bị bỏ.
Ngắt quyền lúc vault khóa rồi thoát app ngay thì toàn bộ quyền cũng bị bỏ (cấp lại là được).

Tên mục phải khớp chính xác. Danh sách tên và tài khoản (không có mật khẩu) chỉ đưa cho agent đã có quyền mọi mục;
khi bật *Tự cho phép key của script* thì mọi agent xem được tên các key đó.

### Khi agent xin mật khẩu

**Cài đặt → Agent → Quyền** có bốn cách, áp dụng cho mọi phiên, agent và script, kể cả shell thường:

| Cách | Agent nhận được gì |
| --- | --- |
| **Hỏi tôi** (mặc định) | App hỏi từng mục, trừ quyền đã cấp riêng |
| **Tự cho phép key của script** | Mục có tên dạng `service/account` thì đưa luôn, mục khác vẫn hỏi |
| **Tự cho phép mọi mục** | Đưa luôn mọi mục, kể cả ngân hàng và thẻ |
| **Chặn tất cả** | Không đưa gì, kể cả agent đã có quyền riêng |

- Hai cách "tự cho phép" áp dụng cho **mọi chương trình chạy dưới tài khoản Mac của bạn**, kể cả chương trình bạn không
  biết là đang chạy. App không phân biệt được agent của bạn với chương trình khác.
- Chỉ bật được khi vault đang mở. Lựa chọn nằm trong `grants.json` đã niêm, nên sửa file không bật được nó.
- Nhật ký vẫn ghi từng lần. Trình duyệt và AutoFill vẫn cần quyền riêng.

Khi vault khóa, app nhắc mở khóa và cho agent chờ tối đa 75 giây; bỏ qua thì 5 phút sau mới nhắc lại. Tắt được ở cùng
trang. Muốn agent chạy lâu thì bật *Giữ vault mở*: yêu cầu của agent không tính là đang dùng vault.

Agent thêm được mục mới bằng `enpass-cli create`. App hỏi trước, trừ khi bạn bật *Cho agent thêm mục mà không hỏi*. Qua app,
agent chỉ đổi được hình của mục đang có, xin gộp key và xin bỏ mục vào thùng rác (xem dưới), không sửa hay xóa hẳn được mục. Tên đã có thì bị từ
chối. Giá trị dài từ 20 ký tự mà một mục `dịch-vụ/loại` khác đang giữ cũng bị từ chối, để mỗi key chỉ có một chỗ cập nhật. Mỗi lần thêm tạo một bản sao lưu; app chỉ giữ 30 bản, nên
agent thêm nhiều mục sẽ đẩy các bản cũ ra.

### Đổi hình của mục

```shell
enpass-agent -json icons                    # tên, tài khoản, uuid, tên miền và hình hiện tại
enpass-agent icons set hinh.json            # [{"uuid": "...", "picture": "file.png"}, ...]
enpass-agent -replace icons set hinh.json   # thay cả hình riêng đang có
```

- `icons` theo cùng quyền xem tên như `list`. `icons set` **luôn hỏi**, kể cả khi đã cho phép mọi mục: app hiện từng hình cạnh
  tên mục rồi mới ghi. Chỉ hình thay đổi. Một lần duyệt là một lần ghi và một bản sao lưu.
- Hình là PNG hoặc JPEG, tối đa 256 KB mỗi hình và 2 MB mỗi lần. Đường dẫn tính từ thư mục của file JSON.
- Mục đã có hình riêng được giữ nguyên nếu không có `-replace`.
- Enpass không công bố cách đánh dấu hình riêng, nên app chép từ một mục mà Enpass đã gắn hình. Vault chưa có mục nào như vậy
  thì lệnh từ chối: gắn hình cho một mục trong Enpass trước. **Chưa kiểm chứng** Enpass hiện và đồng bộ đúng hình do app ghi.

### Dọn mục trùng

```shell
enpass-agent tidy don.json   # [{"uuid": "...", "same_as": "uuid của mục được giữ"}, ...]
```

- Chỉ dành cho agent được xem tên mục, và chỉ với các mục nó thấy tên. App **luôn hỏi**, kèm danh sách từng mục.
- Có `same_as` thì app tự so hai giá trị, khác nhau là từ chối cả danh sách. Không có `same_as` thì hộp thoại ghi rõ mục đó không
  có bản khác.
- Mục chỉ vào thùng rác, khôi phục được. Một lần duyệt là một lần ghi và một bản sao lưu.

### Đổi tên key

```shell
enpass-agent rename ten.json   # [{"uuid": "...", "title": "nocodb.home/api-token"}, ...]
```

- Chỉ dành cho agent được xem tên mục. App **luôn hỏi**, kèm tên cũ và tên mới của từng mục.
- Tên mới phải viết thường theo mẫu `dịch-vụ.nơi-dùng/loại-key`, hoặc `dịch-vụ.nơi-dùng` cho bộ key. Trùng tên đang có thì từ chối cả danh sách.
- Chỉ tên thay đổi. Một lần duyệt là một lần ghi và một bản sao lưu. Script gọi tên cũ phải sửa theo.

### Gộp key của một dịch vụ

Các key luôn dùng cùng nhau nên nằm trong **một mục**, gọi là bộ key: mục loại Mật khẩu, tên là dịch vụ viết thường (`google`), mỗi key là
một trường có nhãn viết thường (`client-id`, `refresh-token`). Script vẫn xin `google/client-id`: app tìm mục đúng tên đó trước,
không có mới tìm trường `client-id` trong mục `google`. Mục loại khác, tên có chữ hoa hay dấu cách, và nhãn thông thường như `password` hay
`email` không bao giờ được coi là key của script.

```shell
enpass-agent merge gop.json   # [{"title": "google", "keys": ["client-id", "client-secret"], "picture": "hinh.png"}, ...]
```

- App **luôn hỏi**, kèm danh sách từng bộ. Lệnh chỉ gửi tên; giá trị không ra khỏi app.
- Ghi chú, trang web, thư mục và tài khoản được mang theo; tài khoản khác với mục đầu thì nằm trong ghi chú. Mục có trường khác, passkey hoặc file đính kèm thì từ chối cả danh sách.
- App đọc lại từng giá trị vừa ghi rồi mới bỏ mục cũ vào thùng rác. Tất cả là một lần ghi và một bản sao lưu, được hết hoặc không đổi gì.
  Lịch sử giá trị cũ ở lại với mục trong thùng rác.
- Quyền cấp theo từng key: *Luôn cho phép* `google/client-id` không mở `google/refresh-token`. Quyền riêng đã cấp cho mục cũ không chuyển sang.
- `enpass-cli` đọc thẳng vault cũng hiểu bộ key, từ bản có lệnh `merge`.

### Khi macOS chặn `enpass-cli`

macOS xét quyền đọc vault theo app khởi chạy lệnh, nên `enpass-cli` chạy từ một agent có thể báo *operation not permitted*
dù chạy từ Terminal thì được. Khi đó `list`, `pass` và `get` (`-field password` hoặc `login`) tự hỏi qua app. `list` và tìm theo
một phần tên chỉ thấy những mục agent được phép xem tên; còn lại phải ghi đúng tên mục. `create` cũng đi qua app.
Các lệnh khác, gồm `show`, sửa và xóa, không đi qua app.

### Thống kê agent

**Cài đặt → Agent** (hoặc mục trên menu bar) có ba tab:

- **Quyền**: các lựa chọn ở trên, lệnh `enpass-agent`, và quyền đã cấp riêng cho từng agent; ngắt từng cái hoặc tất cả.
- **Theo agent**: mỗi agent ở mỗi thư mục xin bao nhiêu lượt, lấy được những mục nào, lần cuối.
- **Nhật ký**: từng yêu cầu, kể cả bị từ chối, sai tên hoặc lúc vault khóa.

Nhật ký giữ 2000 dòng gần nhất ở
`~/Library/Application Support/EnpassCompanion/access.json`, không mã hóa, có tên mục nhưng
không bao giờ có giá trị bí mật.

Giới hạn:

- Chỉ đếm yêu cầu đi qua app. Công cụ tự mở file vault (CLI cũ, script có sẵn PIN) không hiện.
- Tên agent (Claude Code, Codex, OMP…) suy ra từ tiến trình và thư mục làm việc, để bạn đọc;
  chương trình khác có thể đặt tên giả.

## Bảo mật

- Master password đi vào helper `enpass-cli serve` qua stdin, không nằm trong argv hay
  biến môi trường. Kết nối đọc mở ở chế độ chỉ đọc (`PRAGMA query_only`); mỗi lần ghi dùng
  một kết nối riêng, ngắn hạn.
- Khóa vault = tắt helper. Tự khóa khi không dùng (mặc định 10 phút), khi máy ngủ, khóa màn hình
  hoặc đổi user. Bật **Cài đặt → Khóa và bảo mật → Giữ vault mở** thì app không tự khóa trong mọi trường
  hợp đó: chỉ khóa khi bạn bấm *Khóa* hoặc thoát app (mở lại app vẫn phải mở khóa). Trong lúc
  vault mở, ai dùng được máy cũng xem được mật khẩu.
- Mở khóa nhanh: master password được mã hóa bằng khóa nằm trong Secure Enclave, lưu ở
  `~/Library/Application Support/EnpassCompanion/quickunlock.json` (không dùng Keychain).
  Máy có Touch ID thì bắt buộc vân tay; máy không có thì Apple Watch hoặc mật khẩu đăng
  nhập Mac cũng mở được, tức ai biết mật khẩu Mac và ngồi vào máy đều mở được vault.
- Hộp thoại cấp quyền không chống được chương trình đã có quyền Accessibility: nó có
  thể tự bấm nút cho phép.

## Argon2id

Enpass thông báo sẽ chuyển từ PBKDF2 sang Argon2id từ đầu 2027 nhưng chưa công bố định
dạng vault. Code có nhánh thử nghiệm theo tham số họ công bố (10 vòng, 32 MiB, 4 lane),
**chưa được kiểm chứng với vault Argon2id thật**. Đừng nâng cấp Enpass chỉ vì tin rằng
công cụ này sẽ đọc được.

## Test

```shell
go test ./...
go build -o /tmp/enpass-helper ./cmd/enpass-cli
cd macos && ENPASS_HELPER=/tmp/enpass-helper swift test
```

Test chỉ dùng vault giả trong `test/`, phần ghi chạy trên bản sao. Việc gõ vào app khác, phím tắt toàn cục, đọc địa
chỉ trình duyệt, AutoFill và hộp xác thực của macOS phải thử tay. Muốn xem cửa sổ AutoFill khi chưa có profile thì
chạy test với `AUTOFILL_SHOTS=<thư mục có sẵn>`: ảnh được vẽ vào đó.

## Homebrew

Repo này cũng là tap: `Formula/enpass-cli.rb` build CLI từ mã nguồn của tag. Công thức `enpass-cli` trong
kho chính của Homebrew là của tác giả gốc, không phải bản này. Sau mỗi lần phát hành, sửa `url` và `sha256`
rồi push lên `main`; người dùng nhận bản mới bằng `brew update && brew upgrade enpass-cli`.

```shell
curl -fsSL https://github.com/leolionart/enpass-cli/archive/refs/tags/vX.Y.Z.tar.gz | shasum -a 256
```
