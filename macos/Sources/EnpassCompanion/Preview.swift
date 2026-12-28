import AppKit
import CompanionCore
import CryptoKit
import ImageIO

/// The running one-time code. Apart from `Preview`, so each second redraws the code and nothing else.
final class RunningCode: ObservableObject {
    @Published private(set) var code: OneTimeCode?

    private let client: HelperClient
    private var uuid: String?
    private var expires = Date.distantPast
    private var timer: Timer?

    init(client: HelperClient) {
        self.client = client
    }

    func start(_ uuid: String) {
        stop()
        self.uuid = uuid
        update()
        let ticking = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
        ticking.tolerance = 0.1
        RunLoop.main.add(ticking, forMode: .common)
        timer = ticking
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        uuid = nil
        expires = .distantPast
        if code != nil { code = nil }
    }

    /// The vault is asked once per period; in between only the seconds count down.
    private func update() {
        guard let uuid else { return }
        let left = Int(expires.timeIntervalSinceNow.rounded(.up))
        if left > 0, var current = code, left <= current.period {
            current.remaining = left
            if current != code { code = current }
            return
        }
        code = try? client.oneTimeCode(uuid: uuid)
        // codes change on whole seconds of the clock
        let now = Date().timeIntervalSince1970.rounded(.down)
        expires = Date(timeIntervalSince1970: now + Double(code?.remaining ?? 0))
    }
}

/// The entry being looked at: its fields and revealed values.
final class Preview: ObservableObject {
    @Published private(set) var detail: ItemDetail?
    @Published private(set) var revealed: [Int64: String] = [:]
    @Published private(set) var history: [Int64: [OldValue]] = [:]

    let running: RunningCode
    private let client: HelperClient

    init(client: HelperClient) {
        self.client = client
        running = RunningCode(client: client)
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
        running.stop()
        // called often while nothing is shown
        guard detail != nil else { return }
        detail = nil
        revealed = [:]
        history = [:]
    }

    private func load(_ uuid: String?) {
        running.stop()
        detail = uuid.flatMap { try? client.detail(uuid: $0) }
        guard let item = detail?.item, item.hasTOTP, !item.trashed else { return }
        running.start(item.uuid)
    }

    func copyPasskeyFormat() {
        guard let uuid = detail?.item.uuid else { return }
        do {
            let format = try client.passkeyFormat(uuid: uuid)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(format, forType: .string)
            Toast.show("Đã chép định dạng passkey")
        } catch {
            Toast.show(error.localizedDescription, failed: true)
        }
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
/// Files are read and shrunk away from the main thread, once; a redraw only looks in memory.
final class IconStore: ObservableObject {
    /// Changes whenever pictures arrive.
    @Published private(set) var version = 0

    /// Rows show 32 pt and the largest preview 64 pt, twice that in pixels.
    private static let pixels = 128

    private let client: HelperClient
    private let support = IconLocator.supportDirectory(home: NSHomeDirectory())
    private let folder: URL
    private let loader = DispatchQueue(label: "icon-loader", qos: .userInitiated)
    /// Used on `loader` only.
    private var favorites: IconLocator.Favorites?

    /// Every picture until the vault is locked. A cache with a limit would drop pictures still on screen in a large
    /// vault, load them again, drop others, and never stop.
    private var images: [String: NSImage] = [:]
    /// Pictures by file, so the entries of one site share one. Used on `loader` only.
    private var decoded: [String: NSImage] = [:]
    /// Whether an entry has a picture.
    private var known: [String: Bool] = [:]
    private var loading = Set<String>()
    /// Changes on reset, so pictures requested before it are dropped.
    private var session = 0
    private var announcing = false

    private var waiting: [String: Set<String>] = [:]
    private var queue: [String] = []
    private var running = 0

    init(client: HelperClient, folder: URL) {
        self.client = client
        self.folder = folder
    }

    /// What is in memory now. Anything else is fetched, and `version` changes when it is there.
    func image(for item: VaultItem) -> NSImage? {
        let key = Self.key(item)
        if let image = images[key] { return image }
        if known[key] != false { load(item, key) }
        return nil
    }

    /// Whether `image` will not change soon: it is there, or this Mac has none.
    func isSettled(_ item: VaultItem) -> Bool {
        let key = Self.key(item)
        return images[key] != nil || known[key] == false
    }

    /// The pictures Enpass comes with, by file. Empty when they cannot be read.
    func builtIn(_ done: @escaping ([String]) -> Void) {
        loader.async { [support] in
            let files = IconLocator.builtInFiles((try? FileManager.default.subpathsOfDirectory(atPath: support + "/icons/item")) ?? [])
            DispatchQueue.main.async { done(files) }
        }
    }

    /// How many of these entries have a picture on this Mac or already downloaded.
    func count(_ items: [VaultItem]) -> Int {
        items.filter { item in
            let key = Self.key(item)
            if known[key] == nil { load(item, key) }
            return known[key] == true
        }.count
    }

    func reset() {
        session += 1
        images = [:]
        known = [:]
        loading = []
        waiting = [:]
        queue = []
        loader.async {
            self.favorites = nil
            self.decoded = [:]
        }
    }

    func forgetDownloads() {
        reset()
        loader.async { [folder] in try? FileManager.default.removeItem(at: folder) }
        version += 1
    }

    private static func key(_ item: VaultItem) -> String { item.uuid + item.icon + item.urls.joined() }

    private enum Found {
        case image(NSImage)
        case missing
        /// Only the website may have one.
        case ask(String)
    }

    private func load(_ item: VaultItem, _ key: String) {
        guard loading.insert(key).inserted else { return }
        let current = session
        let download = Settings.downloadIcons
        loader.async { [weak self] in
            guard let self else { return }
            let found = autoreleasepool { self.find(item, download: download) }
            DispatchQueue.main.async {
                guard self.session == current else { return }
                switch found {
                case .image(let image): self.store(image, key)
                case .missing: self.settle(key, false)
                case .ask(let host):
                    self.known[key] = false
                    if self.waiting[host] == nil { self.queue.append(host) }
                    self.waiting[host, default: []].insert(key)
                    self.startDownloads()
                }
            }
        }
    }

    private func store(_ image: NSImage, _ key: String) {
        images[key] = image
        settle(key, true)
    }

    private func settle(_ key: String, _ found: Bool) {
        known[key] = found
        loading.remove(key)
        // many arrive together: one redraw for all of them
        guard found, !announcing else { return }
        announcing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.announcing = false
            self.version += 1
        }
    }

    // MARK: on the loader queue

    private func find(_ item: VaultItem, download: Bool) -> Found {
        if let custom = IconLocator.reference(item.icon)?.uuid, !custom.isEmpty,
           let data = try? client.customIcon(uuid: custom), let image = Self.shrink(data) {
            return .image(image)
        }
        let saved = favorites ?? IconLocator.Favorites((try? FileManager.default.contentsOfDirectory(atPath: support + "/fav")) ?? [])
        favorites = saved
        for path in IconLocator.candidates(for: item, support: support, favorites: saved) {
            if let image = picture(path) { return .image(image) }
        }

        guard download, let host = IconLocator.hosts(for: item).first(where: WebIcons.isPublic) else { return .missing }
        let file = file(for: host)
        if let image = picture(file.path) { return .image(image) }
        if FileManager.default.fileExists(atPath: file.path) {
            // an empty file remembers a site without an icon, for a week
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(written) < 7 * 24 * 3600 { return .missing }
        }
        return .ask(host)
    }

    private func picture(_ path: String) -> NSImage? {
        if let image = decoded[path] { return image }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = Self.shrink(data) else { return nil }
        decoded[path] = image
        return image
    }

    /// Decodes at the size shown: websites serve icons of up to 1024 pixels.
    private static func shrink(_ data: Data) -> NSImage? {
        guard !data.isEmpty else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let small = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceShouldCacheImmediately: true,
               kCGImageSourceThumbnailMaxPixelSize: pixels,
           ] as CFDictionary) {
            return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
        }
        // vector formats
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }

    private func file(for host: String) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    // MARK: downloads

    private func startDownloads() {
        while running < 4, !queue.isEmpty {
            let host = queue.removeFirst()
            let current = session
            running += 1
            Task.detached { [weak self] in
                let data = await WebIcons.fetch(host: host) { Self.shrink($0) != nil }
                self?.keep(data, for: host)
                await self?.finish(host: host, image: data.flatMap(Self.shrink), session: current)
            }
        }
    }

    private func keep(_ data: Data?, for host: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? (data ?? Data()).write(to: file(for: host), options: .atomic)
    }

    @MainActor private func finish(host: String, image: NSImage?, session current: Int) {
        running -= 1
        if session == current {
            for key in waiting.removeValue(forKey: host) ?? [] {
                if let image { store(image, key) } else { settle(key, false) }
            }
        }
        startDownloads()
    }
}
