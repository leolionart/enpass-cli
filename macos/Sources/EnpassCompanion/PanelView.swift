import AppKit
import CompanionCore
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: AppModel
    var openWindow: () -> Void = {}

    var body: some View {
        Group {
            if model.unlocked { search } else { LockView(model: model) }
        }
        .frame(width: 800, height: 500, alignment: .top)
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                Field(placeholder: "Tìm tên, tài khoản, địa chỉ, thư mục, ghi chú", text: model.query, focusToken: model.focusToken,
                      size: 19, onChange: { model.query = $0 })
                    .id("search")
                    .frame(height: 28)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            HStack(spacing: 0) {
                list.frame(width: 360)
                Divider()
                ItemPreview(preview: model.preview, icons: model.icons, folders: model.folders, compact: true) { text, what in
                    model.copy(text, what: what, of: model.selected)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            if !model.message.isEmpty {
                Text(model.message).font(.callout).foregroundStyle(.orange).padding(.horizontal, 16).padding(.vertical, 6)
            }
            Divider()
            footer
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // not lazy: a lazy stack kept drawing old rows here, and there are at most 50
                VStack(spacing: 2) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, ranked in
                        row(ranked, active: index == model.selection)
                            .contentShape(Rectangle())
                            .onTapGesture { model.selection = index }
                    }
                    if model.results.isEmpty {
                        Text("Không có mục nào khớp").foregroundStyle(.secondary).padding()
                    }
                }
                .padding(8)
            }
            // rows keep the identity of their entry, never of their position, or the list shows stale rows
            .onChange(of: model.selection) { _, index in
                if model.results.indices.contains(index) { proxy.scrollTo(model.results[index].id) }
            }
            .onChange(of: model.query) { proxy.scrollTo(model.results.first?.id) }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            hint(.fillPassword, "Mật khẩu")
            hint(.fillBoth, "Cả hai")
            hint(.fillLogin, "Tài khoản")
            hint(.fillCode, "Điền OTP")
            hint(.copyPassword, "Chép")
            hint(.edit, "Sửa")
            Spacer()
            Text(origin).lineLimit(1).truncationMode(.middle)
            Button { openWindow() } label: { Image(systemName: "macwindow") }.buttonStyle(.glass).help("Mở cửa sổ chính")
            Button { model.lock() } label: { Image(systemName: "lock") }.buttonStyle(.glass).help("Khóa ngay")
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func hint(_ action: ShortcutAction, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(model.shortcuts[action].label).padding(.horizontal, 4).background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
        }
        .fixedSize()
    }

    private var origin: String {
        if let page = model.context.pageURL, let host = Matching.host(of: page) { return host }
        return model.context.appName
    }

    private func row(_ ranked: RankedItem, active: Bool) -> some View {
        HStack(spacing: 10) {
            ItemIcon(item: ranked.item, icons: model.icons, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(ranked.item.title).lineLimit(1)
                Text(ranked.item.login).font(.caption).opacity(0.7).lineLimit(1)
            }
            Spacer()
            if ranked.item.hasPasskey { Image(systemName: "person.badge.key.fill").font(.caption).opacity(0.7).accessibilityLabel("Có passkey") }
            if ranked.item.hasTOTP { Image(systemName: "timer").font(.caption).opacity(0.7) }
            if ranked.matchesContext {
                Text(model.context.pageURL == nil ? "khớp app" : "khớp trang").font(.caption2).opacity(0.8)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(active ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .foregroundStyle(active ? Color.white : Color.primary)
    }
}
