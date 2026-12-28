# enpass-cli

Đọc và ghi vault Enpass trên máy. Ba phần dùng chung một lõi Go:

| Phần | Vị trí |
| --- | --- |
| CLI, và helper `serve` / `request` / browser cho app | `cmd/enpass-cli/` |
| Lõi vault: giải mã, đọc, ghi, đồng bộ, TOTP, passkey | `pkg/enpass/`, `pkg/unlock/` |
| App macOS Enpass Companion (SwiftUI, macOS 26+) | `macos/`; logic ở `CompanionCore`, giao diện ở `EnpassCompanion` |
| Extension Chrome/Arc/Dia/Brave/Edge | `extension/` |
| Extension Raycast (chỉ nhận tên mục, app tự gõ và chép) | `raycast/` |
| Ảnh và nội dung Chrome Web Store | `store/` |

Đọc `macos/README.md` trước khi sửa app, đồng bộ, extension hoặc quyền của agent.

## Lệnh

```shell
make build                                       # CLI, ra ./enpass-cli
go vet ./... && go test ./...
go build -o /tmp/enpass-helper ./cmd/enpass-cli  # Swift test cần helper mới build
cd macos && ENPASS_HELPER=/tmp/enpass-helper swift test
cd raycast && npm run check && npm run build      # extension Raycast; npm run dev để nạp vào Raycast
./macos/build-app.sh                             # đóng gói; --install thay app trong /Applications
```

`build-app.sh` chép cả `extension/` và helper Go vào app, nên sửa hai phần đó cũng phải build lại app.
Gõ vào app khác, phím tắt toàn cục, extension và hộp thoại macOS phải thử tay.

## Không được làm

- Không chạy test hay thử lệnh ghi trên vault thật. Chỉ dùng vault giả trong `test/`, phần ghi chạy trên bản sao.
- Không in hay ghi log mật khẩu, OTP, master password. Master password đi qua stdin, không qua argv hay biến môi trường.
- Không bỏ bước sao lưu trước mỗi lần ghi vault. Sao lưu lỗi thì không ghi.
- Không nới việc so địa chỉ trang hoặc bước hỏi quyền chỉ để tiện hơn.
- Không ghi là "đã hoạt động" với phần chưa kiểm chứng: đồng bộ với Enpass trên thiết bị khác, AutoFill macOS, Argon2id.
- Không commit `macos/profiles/`, `.release-env`.

## Release

- Ghi thay đổi vào mục `Unreleased` của `RELEASE_NOTES.md`.
- Push tag `v*` sẽ chạy GoReleaser và phát hành công khai; chỉ tag khi được yêu cầu.
- Version app nằm trong `macos/build-app.sh`, version extension nằm riêng trong `extension/manifest.json`.
- Đổi dữ liệu mà extension đọc hoặc gửi thì cập nhật `PRIVACY.md` và `store/listing.md`.
