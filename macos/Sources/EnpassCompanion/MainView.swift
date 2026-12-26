import AppKit
import CompanionCore
import SwiftUI

struct MainView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Group {
            if app.unlocked {
                NavigationSplitView {
                    Sidebar(app: app, main: main)
                        .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 300)
                } content: {
                    ItemList(app: app, main: main)
                        .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 420)
                } detail: {
                    DetailColumn(app: app, main: main)
                }
            } else {
                LockView(model: app)
            }
        }
        .frame(minWidth: 920, minHeight: 580)
    }
}

private struct Sidebar: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    private let tiles: [(filter: ItemFilter, name: String, symbol: String, color: Color)] = [
        (.all, "Tất cả", "key.fill", .blue), (.codes, "Mã OTP", "timer", .orange),
        (.favorites, "Yêu thích", "star.fill", .yellow), (.reused, "Trùng", "exclamationmark.triangle.fill", .red),
    ]

    var body: some View {
        List(selection: Binding(get: { main.filter as ItemFilter? }, set: { if let filter = $0 { main.filter = filter } })) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(tiles, id: \.name) { tile in self.tile(tile.filter, tile.name, tile.symbol, tile.color) }
            }
            .padding(.vertical, 4)
            .listRowSeparator(.hidden)
            .selectionDisabled()

            if main.count(.passkeys) > 0 {
                Label("Có passkey", systemImage: "person.badge.key")
                    .badge(main.count(.passkeys))
                    .tag(ItemFilter.passkeys)
            }

            Section("Loại") {
                ForEach(ItemKind.all.filter { main.count(.category($0.id)) > 0 }) { kind in
                    Label(kind.name, systemImage: kind.symbol)
                        .badge(main.count(.category(kind.id)))
                        .tag(ItemFilter.category(kind.id))
                }
            }
            if !app.folders.isEmpty {
                Section("Thư mục") {
                    ForEach(app.folders) { folder in
                        Label(folder.title, systemImage: "folder")
                            .badge(main.count(.folder(folder.uuid)))
                            .tag(ItemFilter.folder(folder.uuid))
                    }
                }
            }
            Section {
                Label("Thùng rác", systemImage: "trash").badge(main.count(.trash)).tag(ItemFilter.trash)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { app.lock() } label: { Label("Khóa", systemImage: "lock.fill") }
                Spacer()
                Button { main.openSettings(main.needsSetup ? .access : .general) } label: {
                    Image(systemName: main.needsSetup ? "exclamationmark.circle.fill" : "gearshape")
                        .foregroundStyle(main.needsSetup ? Color.orange : Color.primary)
                }
                .help("Cài đặt (⌘,)")
            }
            .buttonStyle(.glass)
            .padding(10)
        }
    }

    private func tile(_ filter: ItemFilter, _ name: String, _ symbol: String, _ color: Color) -> some View {
        let active = main.filter == filter
        return Button {
            main.filter = filter
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(active ? color : .white)
                        .frame(width: 24, height: 24)
                        .background(active ? Color.white : color, in: Circle())
                    Spacer()
                    Text("\(main.count(filter))").font(.system(.title3, design: .rounded).weight(.bold))
                }
                Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .padding(9)
            .foregroundStyle(active ? Color.white : Color.primary)
            .background(active ? AnyShapeStyle(color.gradient) : AnyShapeStyle(.quaternary.opacity(0.6)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct ItemList: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        List(selection: Binding(get: { main.selectedID }, set: { main.selectedID = $0; app.touch() })) {
            ForEach(main.filtered) { item in
                HStack(spacing: 10) {
                    ItemIcon(item: item, icons: app.icons, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).lineLimit(1)
                        if !item.login.isEmpty { Text(item.login).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    if item.favorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                    if item.hasPasskey { Image(systemName: "person.badge.key.fill").font(.caption2).foregroundStyle(.secondary).help("Có passkey") }
                    if item.hasTOTP { Image(systemName: "timer").font(.caption2).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 3)
                .tag(item.uuid)
            }
        }
        // a new list is far cheaper than moving hundreds of rows of the old one, and it starts at the top
        .id(main.listID)
        .disabled(main.editor != nil)
        .overlay {
            if main.filtered.isEmpty { ContentUnavailableView.search(text: main.searched) }
        }
        .navigationTitle(main.filterName)
        .navigationSubtitle("\(main.filtered.count) mục")
        .searchable(text: Binding(get: { main.query }, set: { main.query = $0 }), placement: .sidebar, prompt: "Tìm kiếm")
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("Sắp xếp theo", selection: $main.sort) {
                        ForEach(ItemSort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Toggle("Đảo ngược thứ tự", isOn: $main.sortReversed)
                } label: {
                    Label("Sắp xếp", systemImage: "arrow.up.arrow.down")
                }
                .help("Sắp xếp danh sách")
            }
            ToolbarItem {
                Menu {
                    ForEach(ItemKind.all) { kind in
                        Button { main.newItem(kind) } label: { Label(kind.name, systemImage: kind.symbol) }
                    }
                } label: {
                    Label("Thêm mục", systemImage: "plus")
                }
                .disabled(main.editor != nil)
            }
        }
    }
}

private struct DetailColumn: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Group {
            if let editor = main.editor {
                EditorView(editor: editor, folders: app.folders, newFolder: main.newFolder)
            } else {
                ItemPreview(preview: main.preview, icons: app.icons, folders: app.folders) { main.copy($0, what: $1) }
                    .overlay(alignment: .bottom) {
                        if !main.notice.isEmpty {
                            Text(main.notice)
                                .font(.callout)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .glassEffect()
                                .padding(12)
                        }
                    }
            }
        }
        .toolbar { toolbar }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let editor = main.editor {
            ToolbarItem { Button("Hủy") { main.cancelEdit() }.keyboardShortcut(.cancelAction) }
            ToolbarItem(placement: .confirmationAction) {
                SaveButton(editor: editor, save: main.save)
            }
        } else if let item = main.selected {
            if item.trashed {
                ToolbarItem { Button("Khôi phục", systemImage: "arrow.uturn.backward") { main.trash(false) } }
                ToolbarItem { Button("Xóa vĩnh viễn", systemImage: "trash.slash", role: .destructive) { main.purge() } }
            } else {
                ToolbarItemGroup {
                    Button("Yêu thích", systemImage: item.favorite ? "star.fill" : "star") { main.toggleFavorite() }
                    Button("Thùng rác", systemImage: "trash") { main.trash(true) }
                }
                ToolbarSpacer(.fixed)
                ToolbarItem { Button("Sửa") { main.edit() }.help("Sửa (\(app.shortcuts[.edit].label))") }
            }
        }
    }
}

private struct SaveButton: View {
    @ObservedObject var editor: EditorModel
    let save: () -> Void

    var body: some View {
        Button("Lưu", action: save)
            .keyboardShortcut("s", modifiers: .command)
            .buttonStyle(.glassProminent)
            .disabled(editor.title.trimmingCharacters(in: .whitespaces).isEmpty)
    }
}
