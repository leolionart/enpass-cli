# Chrome Web Store listing

Pack with `./store/package.sh`. Images are in `store/images/` (made with a fake vault). Raise `version` in `extension/manifest.json` for every upload.

- **Category**: Tools. **Language**: Vietnamese. **Visibility**: public.
- **Privacy policy**: https://github.com/leolionart/enpass-cli/blob/main/PRIVACY.md
- **Homepage**: https://github.com/leolionart/enpass-cli
- **Support**: https://github.com/leolionart/enpass-cli/issues

## Description

Companion for Enpass điền tài khoản, mật khẩu và mã OTP từ vault Enpass của bạn vào trang web, thông qua app Enpass Companion chạy trên cùng máy Mac.

KHÔNG CHÍNH THỨC: đây là dự án mã nguồn mở độc lập, không do Enpass Technologies làm ra, bảo trợ hay hỗ trợ.

CẦN CÓ TRƯỚC
• Máy Mac chip Apple, macOS 26 trở lên
• App Enpass Companion (miễn phí): https://github.com/leolionart/enpass-cli/releases
• Một vault Enpass trên máy
Không có app thì extension không hoạt động.

TÍNH NĂNG
• Chọn tài khoản ngay dưới ô đăng nhập, bằng chuột hoặc bàn phím
• Tìm trong cả vault và nhớ trang cho lần sau
• Hỏi lưu tài khoản mới, cập nhật mật khẩu vừa đổi
• Gợi ý mật khẩu mạnh khi đăng ký
• Tạo và đăng nhập bằng passkey lưu trong vault, chọn ngay dưới ô đăng nhập, dọn passkey cũ khi trang báo
• Phím tắt ⇧⌘L để điền ngay
• Có công tắc để trình duyệt thôi hỏi lưu mật khẩu

RIÊNG TƯ
• Dữ liệu chỉ đi giữa trình duyệt và app trên máy bạn, không có máy chủ, không theo dõi, không quảng cáo
• Mỗi trình duyệt phải kết nối một lần bằng mã 6 số hiện trong app
• App chỉ đưa mật khẩu cho trang khớp địa chỉ đã lưu, hoặc trang bạn đã xác nhận

GIỚI HẠN
• Giao diện tiếng Việt

ENGLISH: Unofficial, open-source extension. It fills and saves sign-in details from your Enpass vault through the free Enpass Companion app on the same Mac (Apple silicon, macOS 26 or later). It does nothing without that app. The interface is in Vietnamese.

## Single purpose

Fill, save and update sign-in details (account name, password, one-time code, passkey) on websites, using the user's own password vault through the Enpass Companion app installed on the same computer.

## Permission justifications

- **nativeMessaging**: The vault is read only by the Enpass Companion app on the user's Mac. The extension asks that app for matching entries, and passes it a new password when the user signs in, through native messaging. This is the only channel it uses; it has no server.
- **scripting**: Fills the chosen account name, password or one-time code into the page the user is on, and adds the sign-in button to tabs that were already open when the extension was installed.
- **storage**: Keeps the list of sites where the user chose not to be asked again, and, for the current session only, the pending offer to save an account (site, account name, entry titles). Passwords are never stored.
- **privacy**: Only for the switch in the toolbar window that turns the browser's own "offer to save passwords" off or back on (passwordSavingEnabled). It changes only when the user presses the switch.
- **favicon**: Shows the site's icon next to each account in the list, from the browser's own cache.
- **Host permissions (http and https sites)**: Users have accounts on any website, so a password manager must recognise sign-in fields wherever they appear. The content script only looks for sign-in, one-time code and new-password fields, shows a button in them, passes passkey requests and passkey updates of the page to the app, and reads what was typed when a form with a password is submitted so it can offer to save it. The page address and those values go only to the app on the same computer.
- **Remote code**: No. All code is in the package.

## Data usage

Collected (handled): personally identifiable information (account names or e-mail addresses), authentication information (passwords, one-time codes), web history (address of the page being filled), website content (values of sign-in fields).
Not: health, financial, personal communications, location, user activity.
All three certifications apply: not sold or transferred, not used for unrelated purposes, not used for creditworthiness.

## Test instructions

The extension works with a macOS app, so it needs a Mac with Apple silicon and macOS 26 or later.

1. Download the file EnpassCompanion-…-macos-arm64.zip from https://github.com/leolionart/enpass-cli/releases/latest, unzip it and move EnpassCompanion.app to /Applications. It is not notarized: on first launch choose Open Anyway in System Settings > Privacy & Security.
2. An Enpass vault is required. Install the free Enpass app from the Mac App Store or enpass.io, create a vault and add a login with a website address.
3. Open Enpass Companion once and give it the permissions it asks for.
4. Install the extension. It opens a page that asks to unlock the vault in the app (the vault's master password) and then for a code. Type the six digits the app shows in the corner of the screen.
5. Open the website of that login, click the account field and choose the account.

Without the app, the toolbar button opens the same page, which offers the download. No account with us is needed; there is no server.
