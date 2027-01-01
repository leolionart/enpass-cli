import AppKit
import CompanionCore
import SwiftUI

struct MainView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel
    @ObservedObject var welcome: WelcomeModel

    var body: some View {
        Group {
            if welcome.active {
                WelcomeView(app: app, main: main, welcome: welcome, browsers: main.browsers)
            } else if app.unlocked {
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
                LockView(model: app, showGuide: { welcome.start() })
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
            // above the kinds and folders, which can be a long way down
            Label("Thùng rác", systemImage: "trash").badge(main.count(.trash)).tag(ItemFilter.trash)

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
        ScrollViewReader { list in
            rows.onChange(of: app.itemsVersion) {
                guard let uuid = main.takeSaved() else { return }
                // the list has the new row only after this update
                DispatchQueue.main.async { list.scrollTo(uuid) }
            }
        }
    }

    private var rows: some View {
        List(selection: Binding(get: { main.selection }, set: { main.selection = $0; app.touch() })) {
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
        .contextMenu(forSelectionType: String.self) { ids in ItemMenu(app: app, main: main, items: main.listed(ids)) }
        .onDeleteCommand { main.trash(true) }
        // a new list is far cheaper than moving hundreds of rows of the old one, and it starts at the top
        .id(main.listID)
        .disabled(main.editor != nil)
        .overlay {
            if main.filtered.isEmpty {
                if main.filter == .trash, main.searched.isEmpty {
                    ContentUnavailableView("Thùng rác trống", systemImage: "trash", description: Text("Mục bạn bỏ đi nằm ở đây và khôi phục được."))
                } else {
                    ContentUnavailableView.search(text: main.searched)
                }
            }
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
                EditorView(editor: editor, icons: app.icons, items: app.items, folders: app.folders, newFolder: main.newFolder)
            } else if main.selection.count > 1 {
                SelectionView(app: app, main: main)
            } else {
                ItemPreview(preview: main.preview, icons: app.icons, folders: app.folders,
                            changeIcon: { if let item = main.selected { main.edit(item, icon: true) } },
                            removePasskey: main.removePasskey) { main.copy($0, what: $1) }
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

/// What a right click offers for the entries under it.
private struct ItemMenu: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel
    let items: [VaultItem]

    private var ids: Set<String> { Set(items.map(\.uuid)) }

    var body: some View {
        if main.editor != nil || items.isEmpty {
            EmptyView()
        } else if items.allSatisfy(\.trashed) {
            Button(items.count == 1 ? "Khôi phục" : "Khôi phục \(items.count) mục", systemImage: "arrow.uturn.backward") { main.trash(false, ids) }
            if items.count == 1 {
                Divider()
                Button("Xóa vĩnh viễn…", systemImage: "trash.slash", role: .destructive) {
                    main.selectedID = items[0].uuid
                    main.purge()
                }
            }
        } else {
            if items.count == 1 { single(items[0]) }
            if items.count == 2 { Button("Gộp 2 mục…", systemImage: "arrow.triangle.merge") { main.merge(items[0], items[1]) } }
            let marked = items.allSatisfy(\.favorite)
            Button(marked ? "Bỏ yêu thích" : "Yêu thích", systemImage: marked ? "star.slash" : "star") { main.favorite(!marked, ids) }
            if !app.folders.isEmpty {
                Menu("Thêm vào thư mục", systemImage: "folder.badge.plus") {
                    ForEach(app.folders) { folder in Button(folder.title) { main.add(ids, to: folder) } }
                }
            }
            Divider()
            Button(items.count == 1 ? "Bỏ vào thùng rác" : "Bỏ \(items.count) mục vào thùng rác…", systemImage: "trash", role: .destructive) {
                main.trash(true, ids)
            }
        }
    }

    @ViewBuilder private func single(_ item: VaultItem) -> some View {
        if !item.login.isEmpty {
            Button("Sao chép tài khoản", systemImage: "person") { app.copy(item.login, what: "tài khoản", of: item) }
        }
        if item.hasPassword {
            Button("Sao chép mật khẩu", systemImage: "key") { report(app.copyPassword(of: item)) }
        }
        if item.hasTOTP {
            Button("Sao chép mã OTP", systemImage: "timer") { report(app.copyCode(of: item)) }
        }
        Divider()
        Button("Sửa…", systemImage: "pencil") { main.edit(item) }
        Button("Đổi icon…", systemImage: "photo") { main.edit(item, icon: true) }
        let partners = item.partners(in: app.items).prefix(8)
        if !partners.isEmpty {
            Menu("Gộp với", systemImage: "arrow.triangle.merge") {
                ForEach(partners) { other in
                    Button([other.title, other.login, other.hasPasskey ? "passkey" : ""].filter { !$0.isEmpty }.joined(separator: " · ") + "…") { main.merge(item, other) }
                }
            }
        }
    }

    private func report(_ problem: String?) {
        if let problem { Toast.show(problem, failed: true) }
    }
}

/// Beside the list while several entries are marked.
private struct SelectionView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        let items = main.listed(main.selection)
        VStack(spacing: 16) {
            HStack(spacing: -14) {
                ForEach(items.prefix(5)) { ItemIcon(item: $0, icons: app.icons, size: 52) }
            }
            Text("\(items.count) mục đang chọn").font(.title2.weight(.bold))
            HStack(spacing: 10) {
                if items.allSatisfy(\.trashed) {
                    Button("Khôi phục", systemImage: "arrow.uturn.backward") { main.trash(false) }.buttonStyle(.glassProminent)
                } else {
                    if items.count == 2, !items.contains(where: \.trashed) {
                        Button("Gộp…", systemImage: "arrow.triangle.merge") { main.merge(items[0], items[1]) }
                    }
                    Button("Yêu thích", systemImage: "star") { main.favorite(true, main.selection) }
                    if !app.folders.isEmpty {
                        Menu("Thêm vào thư mục", systemImage: "folder.badge.plus") {
                            ForEach(app.folders) { folder in Button(folder.title) { main.add(main.selection, to: folder) } }
                        }
                        .fixedSize()
                    }
                    Button("Thùng rác…", systemImage: "trash", role: .destructive) { main.trash(true) }
                }
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            Text("⌘ và ⇧ để chọn thêm, bấm một mục để bỏ chọn.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
