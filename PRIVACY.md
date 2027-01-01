# Privacy policy: Companion for Enpass (browser extension)

Last updated: 28 December 2026

*Tiếng Việt ở bên dưới.*

Companion for Enpass is an independent, open-source project. It is not made, endorsed or supported by Enpass Technologies.

The extension fills and saves sign-in details using the Enpass Companion app on the same Mac. It has no server, no account, no
analytics and no advertising. The developer never receives any of your data.

## What the extension handles

| Data | When | Where it goes |
| --- | --- | --- |
| Address of the page | You click a sign-in field, open the toolbar window, use the shortcut or submit a sign-in form | To the app on your Mac, to find matching entries |
| Account name and password you type | You submit a sign-in, sign-up or change-password form | To the app on your Mac, to offer to save or update the entry. The app holds them in memory for at most 10 minutes and writes them to your vault only when you press save |
| Account names, passwords and one-time codes from your vault | You choose an entry | From the app into the page you chose to fill |
| When a website asks for a passkey: its name, the account name and identifiers it sends | You create or use a passkey on it | To the app on your Mac, which asks you first. When it asks inside a frame, the address of the page around it is sent too. A new passkey is stored in your vault. The page gets a public key or a signature, never the private key |
| When a website says that a passkey is no longer accepted or its account was renamed: the identifiers and names it sends | The website reports it | To the app on your Mac, which asks before it removes or renames the passkey. The page is not told the outcome |
| When a website asks whether this Mac can use passkeys: only that the app is connected | The browser itself would say no | From the app to the page, as yes or no |
| What you type in the search box | You search | To the app on your Mac |
| The six-digit code the app shows | You connect the browser | To the app on your Mac, which checks it. It works once and is not stored |

The extension and the app talk through Chrome native messaging, which stays on your computer. The extension sends nothing over the network.

If you connect the app to a WebDAV server, the app sends your vault there, encrypted with your master password, and signs in with the user name and password you typed. Nothing is sent before you connect.

## What is stored in the browser

- Sites where you chose "do not ask again", and the extension version it last reloaded for: until you remove the extension.
- While an offer to save is open: its number, the site, the account name and the titles of matching entries. While a sign-in is in
  progress, the account name typed on the previous page. Both are in session memory, which the browser clears when it closes.

Passwords and one-time codes are never stored by the extension.

## Sharing

No data is sold, or transferred to anyone. No data is used for anything except filling and saving sign-in details. The use of
information received from Chrome APIs complies with the
[Chrome Web Store User Data Policy](https://developer.chrome.com/docs/webstore/program-policies/user-data-faq), including the
Limited Use requirements.

## Your choices

- Each browser needs your permission in the app once. Withdraw it in the app under Settings → Agent.
- Removing the extension deletes everything it stored in the browser.

## Contact

Questions: <https://github.com/leolionart/enpass-cli/issues>

---

# Chính sách quyền riêng tư: Companion for Enpass (extension trình duyệt)

Companion for Enpass là dự án mã nguồn mở độc lập, không do Enpass Technologies làm ra, bảo trợ hay hỗ trợ.

Extension điền và lưu thông tin đăng nhập thông qua app Enpass Companion trên cùng máy Mac. Không có máy chủ, tài khoản, công cụ
theo dõi hay quảng cáo. Nhà phát triển không nhận được dữ liệu nào của bạn.

- **Địa chỉ trang, tài khoản và mật khẩu bạn nhập khi gửi form, nội dung bạn tìm**: chỉ chuyển cho app trên máy bạn. App giữ mật khẩu
  trong bộ nhớ tối đa 10 phút và chỉ ghi vào vault khi bạn bấm lưu.
- **Mã 6 số khi kết nối**: chỉ chuyển cho app trên máy bạn để kiểm tra, dùng một lần, không được lưu.
- **Khi trang xin passkey**: tên trang (và trang bao ngoài nếu là trang nhúng), tên tài khoản và mã định danh trang gửi chỉ chuyển cho app, app hỏi bạn trước. Trang chỉ nhận
  khóa công khai hoặc chữ ký, không bao giờ nhận khóa riêng.
- **Khi trang báo passkey đã bỏ hoặc đổi tên**: mã định danh và tên trang gửi chỉ chuyển cho app, app hỏi trước khi xóa hay đổi. Trang
  không biết kết quả. Khi trang hỏi máy có dùng được passkey không, trang chỉ biết có hoặc không.
- **Tài khoản, mật khẩu, mã OTP trong vault**: chỉ đi từ app vào trang bạn chọn điền.
- **Lưu trong trình duyệt**: các trang bạn chọn không hỏi nữa, số phiên bản extension; và tạm thời trong phiên là tên trang, tên tài
  khoản, tên mục đang chờ lưu. Extension không bao giờ lưu mật khẩu hay mã OTP.
- Dữ liệu không được bán, không chuyển cho ai và không dùng cho mục đích nào khác. Gỡ extension là xóa hết những gì nó lưu.

Liên hệ: <https://github.com/leolionart/enpass-cli/issues>
