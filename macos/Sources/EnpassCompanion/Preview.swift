import AppKit
import CompanionCore
import CryptoKit

/// The entry being looked at: its fields, the running one-time code and revealed values.
final class Preview: ObservableObject {
    @Published private(set) var detail: ItemDetail?
    @Published private(set) var code: OneTimeCode?
    @Published private(set) var revealed: [Int64: String] = [:]
    @Published private(set) var history: [Int64: [OldValue]] = [:]

    private let client: HelperClient
    private var timer: Timer?

    init(client: HelperClient) {
        self.client = client
    }

    func show(_ uuid: String?) {
        if uuid != nil, uuid == detail?.item.uuid { return reload() }
        clear()
        load(uuid)
    }

    func reload() {
        let uuid = detail?.item.uuid
        history = [:]
        load(uuid)
    }

    func clear() {
        timer?.invalidate()
        detail = nil
        code = nil
        revealed = [:]
        history = [:]
    }

    private func load(_ uuid: String?) {
        timer?.invalidate()
        code = nil
        detail = uuid.flatMap { try? client.detail(uuid: $0) }
        guard let item = detail?.item, item.hasTOTP, !item.trashed else { return }
        tick()
        let ticking = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticking, forMode: .common)
        timer = ticking
    }

    private func tick() {
        guard let uuid = detail?.item.uuid else { return }
        code = try? client.oneTimeCode(uuid: uuid)
    }

    /// The plain value of a field, fetched only when it is secret.
    func value(of field: ItemField) -> String? {
        guard let uuid = detail?.item.uuid else { return nil }
        return field.secret ? try? client.reveal(uuid: uuid, field: field.uid) : field.value
    }

    func toggleReveal(_ field: ItemField) {
        if revealed[field.uid] != nil {
            revealed[field.uid] = nil
            return
        }
        guard let plain = value(of: field) else { return }
        revealed[field.uid] = plain
        let uuid = detail?.item.uuid
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            if self?.detail?.item.uuid == uuid { self?.revealed[field.uid] = nil }
        }
    }

    func toggleHistory(_ field: ItemField) {
        if history[field.uid] != nil {
            history[field.uid] = nil
            return
        }
        guard let uuid = detail?.item.uuid else { return }
        history[field.uid] = (try? client.history(uuid: uuid, field: field.uid)) ?? []
    }
}

/// Entry pictures: from the vault, from the images Enpass keeps on this Mac, or from the website.
final class IconStore: ObservableObject {
    /// Changes whenever a downloaded picture arrives.
    @Published private(set) var version = 0

    private let client: HelperClient
    private let support = IconLocator.supportDirectory(home: NSHomeDirectory())
    private let folder: URL
    private var favorites = IconLocator.Favorites([])
    private var cache: [String: NSImage?] = [:]
    private var queue: [String] = []
    private var asked = Set<String>()
    private var running = 0

    init(client: HelperClient, folder: URL) {
        self.client = client
        self.folder = folder
        reset()
    }

    func image(for item: VaultItem) -> NSImage? {
        let key = item.uuid + item.icon + item.urls.joined()
        if let cached = cache[key] { return cached ?? downloaded(for: item) }
        let found = local(for: item)
        cache[key] = found
        return found ?? downloaded(for: item)
    }

    /// How many of these entries have a picture on this Mac or already downloaded.
    func count(_ items: [VaultItem]) -> Int {
        items.filter { image(for: $0) != nil }.count
    }

    func reset() {
        cache = [:]
        asked = []
        queue = []
        favorites = IconLocator.Favorites((try? FileManager.default.contentsOfDirectory(atPath: support + "/fav")) ?? [])
    }

    func forgetDownloads() {
        try? FileManager.default.removeItem(at: folder)
        reset()
        version += 1
    }

    private func local(for item: VaultItem) -> NSImage? {
        if let custom = IconLocator.reference(item.icon)?.uuid, !custom.isEmpty,
           let data = try? client.customIcon(uuid: custom), let image = NSImage(data: data) {
            return image
        }
        return IconLocator.candidates(for: item, support: support, favorites: favorites).lazy
            .compactMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
            .compactMap(NSImage.init(data:))
            .first
    }

    private func file(for host: String) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    private func downloaded(for item: VaultItem) -> NSImage? {
        guard Settings.downloadIcons, let host = IconLocator.hosts(for: item).first(where: WebIcons.isPublic) else { return nil }
        let file = file(for: host)
        if let data = try? Data(contentsOf: file) {
            if let image = NSImage(data: data) { return image }
            // an empty file remembers a site without an icon, for a week
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(written) < 7 * 24 * 3600 { return nil }
        }
        if asked.insert(host).inserted {
            queue.append(host)
            // not while a view is being drawn
            DispatchQueue.main.async { self.startDownloads() }
        }
        return nil
    }

    private func startDownloads() {
        while running < 4, !queue.isEmpty {
            let host = queue.removeFirst()
            running += 1
            Task.detached { [weak self] in
                let data = await WebIcons.fetch(host: host) { NSImage(data: $0)?.isValid == true }
                await self?.finish(host: host, data: data)
            }
        }
    }

    @MainActor private func finish(host: String, data: Data?) {
        running -= 1
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? (data ?? Data()).write(to: file(for: host), options: .atomic)
        if data != nil { version += 1 }
        startDownloads()
    }
}
