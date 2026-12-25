import AppKit
import CompanionCore
import SwiftUI
import Vision

/// A draft of one entry. Stored secrets are not loaded unless the user asks to see them.
final class EditorModel: ObservableObject {
    struct Row: Identifiable {
        let id = UUID()
        var uid: Int64
        var type: String
        var label: String
        var value: String
        var secret: Bool
        var deleted = false
        /// The value was typed, pasted or generated and has to be written.
        var touched = false
        var visible = false
        let original: ItemField?
    }

    @Published var title: String
    @Published var note: String
    @Published var category: String
    @Published var favorite: Bool
    @Published var folders: Set<String>
    @Published var rows: [Row]
    @Published var error = ""

    let uuid: String
    private let revision: Int64
    private let template: String
    private let icon: String
    private let client: HelperClient

    init(new kind: ItemKind, client: HelperClient) {
        uuid = ""
        revision = 0
        template = kind.id + ".default"
        icon = kind.iconJSON
        title = ""
        note = ""
        category = kind.id
        favorite = false
        folders = []
        rows = kind.fields.map { Row(uid: $0.uid, type: $0.type, label: $0.label, value: "", secret: $0.secret, original: nil) }
        self.client = client
    }

    init(_ detail: ItemDetail, client: HelperClient) {
        uuid = detail.item.uuid
        revision = detail.item.revision
        template = detail.item.template
        icon = detail.item.icon
        title = detail.item.title
        note = detail.note
        category = detail.item.category
        favorite = detail.item.favorite
        folders = Set(detail.item.folders)
        rows = detail.fields.map { Row(uid: $0.uid, type: $0.type, label: $0.label, value: $0.value, secret: $0.secret, original: $0) }
        self.client = client
    }

    var isNew: Bool { uuid.isEmpty }

    func set(_ id: UUID, value: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].value != value else { return }
        rows[index].value = value
        rows[index].touched = true
    }

    func update(_ id: UUID, _ change: (inout Row) -> Void) {
        if let index = rows.firstIndex(where: { $0.id == id }) { change(&rows[index]) }
    }

    func toggleVisible(_ id: UUID) {
        update(id) { row in
            row.visible.toggle()
            if row.visible, !row.touched, row.secret, let field = row.original, field.hasValue {
                row.value = (try? client.reveal(uuid: uuid, field: field.uid)) ?? ""
            }
        }
    }

    func generate(_ id: UUID) {
        set(id, value: PasswordGenerator.make(length: Settings.generatorLength, symbols: Settings.generatorSymbols))
        update(id) { $0.visible = true }
    }

    func addRow(_ type: String) {
        rows.append(Row(uid: 0, type: type, label: type == "text" ? "Trường mới" : "", value: "",
                        secret: type == "password" || type == "totp", original: nil))
    }

    func remove(_ id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        if rows[index].original == nil { rows.remove(at: index) } else { rows[index].deleted = true }
    }

    /// Reads an otpauth QR code from an image on the clipboard, such as a screenshot.
    func pasteQRCode(into id: UUID) {
        let request = VNDetectBarcodesRequest()
        if let image = NSImage(pasteboard: .general)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            try? VNImageRequestHandler(cgImage: image).perform([request])
        }
        guard let uri = request.results?.compactMap(\.payloadStringValue).first(where: { $0.lowercased().hasPrefix("otpauth://") }) else {
            error = "Clipboard không có ảnh mã QR OTP. Chụp vùng QR bằng ⌃⇧⌘4 rồi bấm lại."
            return
        }
        set(id, value: uri)
        error = ""
    }

    /// Only what differs from the stored entry is sent, so nothing else gets rewritten.
    func edit() -> ItemEdit {
        let fields: [FieldEdit] = rows.compactMap { row in
            if let field = row.original {
                if !row.touched && !row.deleted && row.type == field.type && row.label == field.label && row.secret == field.secret {
                    return nil
                }
                return FieldEdit(uid: field.uid, type: row.type, label: row.label, value: row.touched ? row.value : nil,
                                 secret: row.secret, deleted: row.deleted)
            }
            return FieldEdit(uid: row.uid, type: row.type, label: row.label, value: row.value, secret: row.secret)
        }
        return ItemEdit(uuid: uuid, revision: revision, title: title, note: note, category: category, template: template,
                        icon: icon, favorite: favorite, fields: fields, folders: Array(folders))
    }
}

struct EditorView: View {
    @ObservedObject var editor: EditorModel
    let folders: [VaultFolder]
    let newFolder: () -> Void

    var body: some View {
        Form {
            if !editor.error.isEmpty { Text(editor.error).foregroundStyle(.orange) }
            Section {
                TextField("Tên", text: binding(\.title))
                Picker("Loại", selection: binding(\.category)) {
                    ForEach(ItemKind.all) { Text($0.name).tag($0.id) }
                    if !ItemKind.all.contains(where: { $0.id == editor.category }) {
                        Text(editor.category).tag(editor.category)
                    }
                }
                Toggle("Yêu thích", isOn: binding(\.favorite))
                LabeledContent("Thư mục") { folderMenu }
            }
            Section("Trường") {
                ForEach(editor.rows.filter { !$0.deleted }) { row in fieldRow(row) }
                Menu("Thêm trường", systemImage: "plus") {
                    ForEach(ItemKind.fieldTypes, id: \.self) { type in
                        Button(ItemKind.typeName(type)) { editor.addRow(type) }
                    }
                }
                .fixedSize()
            }
            Section("Ghi chú") {
                TextEditor(text: binding(\.note))
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90)
            }
        }
        .formStyle(.grouped)
    }

    private var folderMenu: some View {
        Menu(editor.folders.isEmpty ? "Không" : "\(editor.folders.count) thư mục") {
            ForEach(folders) { folder in
                Toggle(folder.title, isOn: Binding(
                    get: { editor.folders.contains(folder.uuid) },
                    set: { on in if on { editor.folders.insert(folder.uuid) } else { editor.folders.remove(folder.uuid) } }))
            }
            Divider()
            Button("Thư mục mới…", action: newFolder)
        }
        .fixedSize()
    }

    private func binding<T>(_ path: ReferenceWritableKeyPath<EditorModel, T>) -> Binding<T> {
        Binding(get: { editor[keyPath: path] }, set: { editor[keyPath: path] = $0 })
    }

    private func fieldRow(_ row: EditorModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if row.type == "section" || row.type == "text" {
                    TextField("Nhãn", text: Binding(get: { row.label }, set: { value in editor.update(row.id) { $0.label = value } }))
                        .labelsHidden().textFieldStyle(.plain).font(.caption.weight(.semibold))
                } else {
                    Text(row.label.isEmpty ? ItemKind.typeName(row.type) : row.label).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                if row.type == "text" {
                    Toggle("Ẩn", isOn: Binding(get: { row.secret }, set: { on in editor.update(row.id) { $0.secret = on } }))
                        .toggleStyle(.checkbox).font(.caption)
                }
                Button { editor.remove(row.id) } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Xóa trường")
            }
            if row.type != "section" {
                HStack {
                    input(row)
                    if row.secret {
                        Button { editor.toggleVisible(row.id) } label: { Image(systemName: row.visible ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                    }
                    if row.type == "password" { generator(row) }
                    if row.type == "totp" {
                        Button("Ảnh QR", systemImage: "qrcode.viewfinder") { editor.pasteQRCode(into: row.id) }
                            .help("Lấy từ ảnh mã QR trong clipboard")
                    }
                }
            }
        }
    }

    @ViewBuilder private func input(_ row: EditorModel.Row) -> some View {
        let value = Binding(get: { row.value }, set: { editor.set(row.id, value: $0) })
        let stored = row.original?.hasValue == true && !row.touched
        let hint = row.secret && stored ? "Để trống là giữ nguyên" : (row.type == "totp" ? "Mã bí mật hoặc otpauth://" : "Trống")
        Group {
            if row.secret && !row.visible {
                SecureField("", text: value, prompt: Text(hint))
            } else {
                TextField("", text: value, prompt: Text(hint))
                    .font(row.secret ? .system(.body, design: .monospaced) : .body)
            }
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
    }

    private func generator(_ row: EditorModel.Row) -> some View {
        Menu("Tạo", systemImage: "wand.and.stars") {
            Button("Tạo mật khẩu \(Settings.generatorLength) ký tự") { editor.generate(row.id) }
            Divider()
            ForEach([12, 16, 20, 32], id: \.self) { length in
                Button("Dài \(length)") { Settings.generatorLength = length; editor.generate(row.id) }
            }
            Button(Settings.generatorSymbols ? "Bỏ ký tự đặc biệt" : "Thêm ký tự đặc biệt") {
                Settings.generatorSymbols.toggle()
                editor.generate(row.id)
            }
        }
        .fixedSize()
    }
}
