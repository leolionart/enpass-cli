import AppKit
import CompanionCore
import SwiftUI

struct ItemIcon: View {
    let item: VaultItem
    @ObservedObject var icons: IconStore
    var size: CGFloat = 30

    var body: some View {
        if let image = icons.image(for: item) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        } else {
            Avatar(title: item.title, size: size)
        }
    }
}

/// Watches the code by itself, so the rest of the entry is not redrawn every second.
struct RunningCodeView: View {
    @ObservedObject var running: RunningCode

    var body: some View {
        if let code = running.code { CodeView(code: code) } else { Text("Không tạo được mã").foregroundStyle(.orange) }
    }
}

struct CodeView: View {
    let code: OneTimeCode

    var body: some View {
        HStack(spacing: 10) {
            Text(grouped)
                .font(.system(size: 26, weight: .medium, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
                .foregroundStyle(code.remaining <= 5 ? Color.red : Color.primary)
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(code.remaining) / CGFloat(max(code.period, 1)))
                    .stroke(code.remaining <= 5 ? Color.red : Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(code.remaining)").font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 22, height: 22)
        }
    }

    private var grouped: String {
        let half = code.code.count / 2
        return code.code.prefix(half) + " " + code.code.dropFirst(half)
    }
}

/// A rounded group of rows, as in System Settings.
struct CardGroup<Content: View>: View {
    var title = ""
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 12) }
            VStack(spacing: 0) { content }
                .background(.quinary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// Everything stored in one entry, laid out for reading.
struct ItemPreview: View {
    @ObservedObject var preview: Preview
    let icons: IconStore
    let folders: [VaultFolder]
    var compact = false
    var changeIcon: (() -> Void)?
    var removePasskey: ((Passkey) -> Void)?
    let copy: (_ text: String, _ what: String) -> Void

    private struct Block: Identifiable {
        let id: Int
        var title = ""
        var fields: [ItemField] = []
    }

    var body: some View {
        if let detail = preview.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 12 : 18) {
                    header(detail)
                    if !detail.passkeys.isEmpty {
                        CardGroup(title: "Passkey") {
                            ForEach(Array(detail.passkeys.enumerated()), id: \.offset) { index, passkey in
                                if index > 0 { Divider().padding(.leading, 12) }
                                row(passkey)
                            }
                            if !compact {
                                Divider().padding(.leading, 12)
                                Button("Chép định dạng lưu passkey") { preview.copyPasskeyFormat() }
                                    .help("Chỉ chép kiểu dữ liệu và độ dài, không có khóa, website hay tài khoản")
                                    .controlSize(.small).padding(12)
                            }
                        }
                    }
                    ForEach(blocks(detail)) { block in
                        CardGroup(title: block.title) {
                            ForEach(Array(block.fields.enumerated()), id: \.element.id) { index, field in
                                if index > 0 { Divider().padding(.leading, 12) }
                                row(field)
                            }
                        }
                    }
                    if !detail.note.isEmpty {
                        CardGroup(title: "Ghi chú") {
                            Text(detail.note)
                                .textSelection(.enabled)
                                .lineLimit(compact ? 6 : nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                    }
                    footer(detail)
                }
                .padding(compact ? 16 : 24)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        } else {
            ContentUnavailableView("Chưa chọn mục nào", systemImage: "key.horizontal",
                                   description: Text("Chọn một mục trong danh sách để xem."))
        }
    }

    /// Filled fields, split where the entry has section headings. The code goes first.
    private func blocks(_ detail: ItemDetail) -> [Block] {
        var blocks = [Block(id: 0)]
        for field in detail.fields {
            if field.type == "section" {
                blocks.append(Block(id: blocks.count, title: field.label))
            } else if field.hasValue {
                if field.type == "totp" { blocks[0].fields.insert(field, at: 0) } else { blocks[blocks.count - 1].fields.append(field) }
            }
        }
        return blocks.filter { !$0.fields.isEmpty }
    }

    private func header(_ detail: ItemDetail) -> some View {
        HStack(spacing: 14) {
            if let changeIcon, !detail.item.trashed {
                Button(action: changeIcon) { ItemIcon(item: detail.item, icons: icons, size: 64) }
                    .buttonStyle(.plain).help("Đổi icon").accessibilityLabel("Đổi icon")
            } else {
                ItemIcon(item: detail.item, icons: icons, size: compact ? 44 : 64)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(detail.item.title).font(compact ? .title3.weight(.semibold) : .title.weight(.bold)).textSelection(.enabled)
                    if detail.item.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                }
                Text(ItemKind.of(detail.item.category).name).foregroundStyle(.secondary)
                if detail.item.reused {
                    Label("Mật khẩu đang dùng ở nhiều mục", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func row(_ passkey: Passkey) -> some View {
        func day(_ time: Int64) -> String { Date(timeIntervalSince1970: TimeInterval(time)).formatted(date: .abbreviated, time: .omitted) }
        let dates = [passkey.createdAt > 0 ? "Tạo \(day(passkey.createdAt))" : "", passkey.lastUsed > 0 ? "dùng lần cuối \(day(passkey.lastUsed))" : ""]
        return HStack(spacing: 10) {
            Image(systemName: "person.badge.key.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(passkey.site.isEmpty ? "Passkey" : passkey.site)
                if !passkey.user.isEmpty { Text(passkey.user).font(.callout).foregroundStyle(.secondary) }
                Text(dates.filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            Spacer(minLength: 0)
            if let removePasskey, !passkey.uuid.isEmpty, preview.detail?.item.trashed == false {
                Button("Xóa passkey", systemImage: "trash") { removePasskey(passkey) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Chỉ xóa passkey này, giữ lại mục")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 7 : 10)
    }

    private func row(_ field: ItemField) -> some View {
        let label = field.label.isEmpty ? ItemKind.typeName(field.type) : field.label
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    value(field)
                }
                Spacer(minLength: 8)
                actions(field, label)
            }
            ForEach(Array((preview.history[field.uid] ?? []).enumerated()), id: \.offset) { _, old in
                HStack {
                    Text(Date(timeIntervalSince1970: TimeInterval(old.updatedAt)).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(old.value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    button("doc.on.doc", "Sao chép giá trị cũ") { copy(old.value, "giá trị cũ") }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 7 : 10)
    }

    @ViewBuilder private func value(_ field: ItemField) -> some View {
        if field.type == "totp" {
            RunningCodeView(running: preview.running)
        } else if field.secret {
            Text(preview.revealed[field.uid] ?? "••••••••••").font(.system(.body, design: .monospaced)).textSelection(.enabled)
        } else if field.type == "url" {
            // not the link style: it wraps a long address and centers the lines
            Button {
                let full = field.value.contains("://") ? field.value : "https://" + field.value
                if let url = URL(string: full), url.scheme?.hasPrefix("http") == true { NSWorkspace.shared.open(url) }
            } label: {
                Text(field.value).foregroundStyle(.link).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain).pointerStyle(.link).help(field.value)
        } else {
            Text(field.value).textSelection(.enabled).lineLimit(compact ? 1 : nil).truncationMode(.middle)
        }
    }

    @ViewBuilder private func actions(_ field: ItemField, _ label: String) -> some View {
        if field.secret && field.type != "totp" {
            button(preview.revealed[field.uid] == nil ? "eye" : "eye.slash", "Hiện / ẩn") { preview.toggleReveal(field) }
        }
        if field.historyCount > 0 && !compact {
            button("clock.arrow.circlepath", "Giá trị cũ (\(field.historyCount))") { preview.toggleHistory(field) }
        }
        button("doc.on.doc", "Sao chép") {
            if field.type == "totp" {
                if let code = preview.running.code { copy(code.code, "mã OTP") }
            } else if let plain = preview.value(of: field) {
                copy(plain, label.lowercased())
            }
        }
    }

    @ViewBuilder private func footer(_ detail: ItemDetail) -> some View {
        let names = folders.filter { detail.item.folders.contains($0.uuid) }.map(\.title)
        VStack(alignment: .leading, spacing: 4) {
            if !names.isEmpty { Label(names.joined(separator: ", "), systemImage: "folder") }
            if !compact && detail.item.revision > 0 {
                Text("Sửa lần cuối \(Date(timeIntervalSince1970: TimeInterval(detail.item.revision)).formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 12)
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 16, height: 16) }
            .buttonStyle(.borderless)
            .help(help)
    }
}
