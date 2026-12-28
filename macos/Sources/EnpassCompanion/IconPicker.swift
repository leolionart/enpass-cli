import AppKit
import CompanionCore
import SwiftUI
import UniformTypeIdentifiers

enum IconSource: String, CaseIterable {
    case website = "Website"
    case builtIn = "Có sẵn"
    case vault = "Trong vault"
    case file = "Tải lên"
}

/// The icon the entry will have once it is saved.
struct DraftIcon: View {
    @ObservedObject var editor: EditorModel
    let icons: IconStore
    var size: CGFloat = 48

    var body: some View {
        if let picture = editor.picture, let image = NSImage(data: picture.png) {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: size, height: size)
                .background(.white)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            ItemIcon(item: editor.draft, icons: icons, size: size)
        }
    }
}

/// Chooses an icon for the entry being edited. Nothing is written before the entry is saved.
struct IconPicker: View {
    @ObservedObject var editor: EditorModel
    let icons: IconStore
    let items: [VaultItem]

    private let columns = [GridItem(.adaptive(minimum: 50), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                DraftIcon(editor: editor, icons: icons, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Icon của mục").font(.headline)
                    Text("Được ghi khi bạn bấm Lưu.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Tự động") { editor.useAutomaticIcon() }.help("Icon website nếu có, không thì theo loại mục")
                Button("Xong") { editor.choosingIcon = false }.buttonStyle(.borderedProminent)
            }
            Picker("Nguồn", selection: Binding(get: { editor.iconSource }, set: { editor.iconSource = $0; editor.iconProblem = "" })) {
                ForEach(IconSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Group {
                switch editor.iconSource {
                case .website: website
                case .builtIn: builtIn
                case .vault: vault
                case .file: file
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if !editor.iconProblem.isEmpty { Text(editor.iconProblem).font(.callout).foregroundStyle(.orange) }
        }
        .padding(16)
        .frame(width: 440, height: 420)
    }

    @ViewBuilder private var website: some View {
        let hosts = editor.hosts
        if hosts.isEmpty {
            ContentUnavailableView("Mục chưa có trang web", systemImage: "globe", description: Text("Thêm trường Trang web rồi mở lại bảng này."))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(hosts, id: \.self) { host in
                    let icon = IconLocator.website(editor.icon, host: host)
                    choice(icon, host) {
                        HStack(spacing: 10) {
                            ItemIcon(item: editor.sample(icon, title: host), icons: icons, size: 36)
                            Text(host).lineLimit(1).truncationMode(.middle)
                            Spacer()
                        }
                        .padding(6)
                    }
                }
                Text("Chữ cái trên nền màu nghĩa là chưa tải được icon của trang.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var builtIn: some View {
        if let files = editor.builtIn {
            let words = editor.iconQuery.lowercased()
            let found = words.isEmpty ? files : files.filter { $0.lowercased().contains(words) }
            if files.isEmpty {
                ContentUnavailableView("Không tìm thấy bộ icon", systemImage: "square.grid.2x2",
                                       description: Text("Bộ này nằm trong dữ liệu của app Enpass trên máy. Mở Enpass một lần rồi thử lại."))
            } else {
                VStack(spacing: 10) {
                    TextField("Tìm", text: Binding(get: { editor.iconQuery }, set: { editor.iconQuery = $0 }), prompt: Text("Tìm theo tên tiếng Anh: bank, server, google…"))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(found, id: \.self) { file in
                                let icon = IconLocator.builtIn(editor.icon, file: file)
                                choice(icon, String(file.split(separator: "/").last ?? "").replacingOccurrences(of: "_", with: " ")) {
                                    ItemIcon(item: editor.sample(icon), icons: icons, size: 40).padding(4)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            ProgressView().controlSize(.small).onAppear { editor.loadBuiltIn(icons) }
        }
    }

    @ViewBuilder private var vault: some View {
        var seen = Set<String>()
        let own = items.compactMap { item -> (id: String, item: VaultItem)? in
            guard !item.trashed, let id = IconLocator.reference(item.icon)?.uuid, !id.isEmpty, seen.insert(id).inserted else { return nil }
            return (id, item)
        }
        if own.isEmpty {
            ContentUnavailableView("Chưa có ảnh nào", systemImage: "photo.on.rectangle", description: Text("Ảnh bạn tải lên cho các mục sẽ hiện ở đây để dùng lại."))
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(own, id: \.id) { entry in
                        choice(IconLocator.own(editor.icon, uuid: entry.id), "Đang dùng cho \(entry.item.title)") {
                            ItemIcon(item: entry.item, icons: icons, size: 40).padding(4)
                        }
                    }
                }
            }
        }
    }

    private var file: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.badge.plus").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("Kéo ảnh vào đây").font(.headline)
            HStack {
                Button("Chọn ảnh…") { Dialog.afterClick(chooseFile) }
                Button("Dán ảnh") { paste() }
            }
            Text("Nên dùng ảnh vuông từ 256 × 256 px. PNG, JPEG, HEIC, WebP, ICO hay ICNS đều được. App tự thu nhỏ và thêm nền trong suốt nếu ảnh không vuông.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            read(url)
            return true
        }
    }

    private func choice<Content: View>(_ icon: String, _ help: String, @ViewBuilder _ content: () -> Content) -> some View {
        let active = editor.picture == nil && editor.icon == icon
        return Button { editor.use(icon: icon) } label: {
            content()
                .background(active ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(active ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Chọn ảnh làm icon"
        if panel.runModal() == .OK, let url = panel.url { read(url) }
        // the panel may have taken the popover away
        editor.choosingIcon = true
    }

    private func read(_ url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 50_000_000 else { return editor.iconProblem = "Ảnh quá lớn, chọn ảnh dưới 50 MB." }
        editor.use(image: try? Data(contentsOf: url))
    }

    private func paste() {
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first { return read(url) }
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return editor.iconProblem = "Clipboard không có ảnh." }
        editor.use(image: data)
    }
}
