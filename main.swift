// NoCap: a screenshot drawer that hides in the bottom left corner of the screen.
// Closed, it is a faint sliver of glass at the screen edge. Hover it and a small
// glass folder rises with the most recent screenshots.
// A screenshot stays in the drawer for 7 days, then leaves the drawer but stays in the folder.
// 30 days after it was taken, it is moved to the Trash.

import AppKit
import ImageIO
import ServiceManagement

// MARK: - Layout

enum L {
    static let cols = 3
    static let rows = 3
    static let maxShots = cols * rows
    static let cellW: CGFloat = 96
    static let cellH: CGFloat = 64
    static let gap: CGFloat = 8
    static let pad: CGFloat = 14
    static let gridW = CGFloat(cols) * cellW + CGFloat(cols - 1) * gap
    static let gridH = CGFloat(rows) * cellH + CGFloat(rows - 1) * gap
    static let folderW = gridW + pad * 2
    static let foot: CGFloat = 30                // footer row inside the folder body
    static let bodyH = foot + 4 + gridH + pad
    static let tabH: CGFloat = 24
    static let tabW: CGFloat = 96
    static let tabX: CGFloat = 14
    static let tabTuck: CGFloat = 14             // how far the tab runs down behind the body
    static let folderH = bodyH + tabH
    static let margin: CGFloat = 10
    static let peek: CGFloat = 4                 // all that shows when closed
    static let openY: CGFloat = 10               // the open folder floats just above the screen edge
    static let closedY = peek - folderH
    static let openSize = NSSize(width: margin + folderW + margin, height: openY + folderH + 26)
    static let closedSize = NSSize(width: margin + tabX + tabW + 10, height: 10)
    static let closedAlpha: CGFloat = 0.55
}

// MARK: - Model

struct Shot: Equatable {
    let url: URL
    let created: Date
}

final class Store {
    static let keepDays = 7        // days a shot is shown in the drawer
    static let deleteDays = 30     // days until the file is moved to the Trash
    static let exts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif"]

    private(set) var dir: URL
    private(set) var shots: [Shot] = []
    private(set) var denied = false
    /// Called on the main thread. The flag is true when a new screenshot arrived.
    var onChange: ((Bool) -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var followUp: DispatchWorkItem?
    private var scannedOnce = false
    private var scanning = false
    private var scanAgain = false
    private let io = DispatchQueue(label: "nocap.scan", qos: .utility)
    private var timer: Timer?

    init() {
        dir = Store.screenshotLocation()
    }

    /// Where macOS saves screenshots right now (Desktop unless the setting was changed).
    static func screenshotLocation() -> URL {
        let domain = "com.apple.screencapture" as CFString
        CFPreferencesAppSynchronize(domain)
        if let loc = CFPreferencesCopyAppValue("location" as CFString, domain) as? String, !loc.isEmpty {
            return URL(fileURLWithPath: (loc as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0].standardizedFileURL
    }

    func start() {
        rescan()
        // Every 10 minutes: ages old shots out of the drawer and catches anything the watcher missed.
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.rescan() }
    }

    private func watch() {
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s else { return }
            if !s.data.intersection([.delete, .rename]).isEmpty {
                // The folder itself was replaced: drop this watcher, rescan() arms a new one.
                s.cancel()
                if self.source === s { self.source = nil }
            }
            self.scheduleRescan()
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    private func scheduleRescan() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.rescan() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
        // A second look a little later, for files whose screenshot tag is written after the file appears.
        followUp?.cancel()
        let f = DispatchWorkItem { [weak self] in self?.rescan() }
        followUp = f
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: f)
    }

    static func isScreenshot(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix("Screenshot") || name.hasPrefix("Screen Shot") { return true }
        return getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }

    /// Folders NoCap will never trash from, even if screenshots are pointed at them.
    static func mayTrash(in dir: URL) -> Bool {
        let fm = FileManager.default
        var protected: Set<String> = ["/", fm.homeDirectoryForCurrentUser.standardizedFileURL.path]
        for d in [FileManager.SearchPathDirectory.desktopDirectory, .documentDirectory, .downloadsDirectory, .picturesDirectory] {
            if let u = fm.urls(for: d, in: .userDomainMask).first { protected.insert(u.standardizedFileURL.path) }
        }
        return !protected.contains(dir.standardizedFileURL.path)
    }

    /// Runs off the main thread. Lists the folder, keeps the last 7 days for the drawer,
    /// and moves screenshots older than 30 days to the Trash. Returns nil if the folder can't be read.
    private static func scan(_ dir: URL) -> [Shot]? {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys),
                                                      options: [.skipsHiddenFiles]) else { return nil }
        let cutoff = Date().addingTimeInterval(-Double(keepDays) * 86400)
        let deleteCutoff = Date().addingTimeInterval(-Double(deleteDays) * 86400)
        let trashAllowed = mayTrash(in: dir)
        var found: [Shot] = []
        for url in items where exts.contains(url.pathExtension.lowercased()) && isScreenshot(url) {
            // Plain files only: never a folder, never a link.
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true,
                  let created = v.creationDate else { continue }
            if created < deleteCutoff {
                // 30 days old: to the Trash (not erased), so it can still be put back.
                if trashAllowed {
                    do { try fm.trashItem(at: url, resultingItemURL: nil) }
                    catch { NSLog("NoCap: could not trash \(url.lastPathComponent): \(error.localizedDescription)") }
                }
                continue
            }
            // Older than 7 days: it leaves the drawer. The file stays in the folder.
            if created < cutoff { continue }
            found.append(Shot(url: url, created: created))
        }
        found.sort { $0.created > $1.created }
        return found
    }

    /// Scans in the background (a permission prompt or a slow folder must never freeze the drawer),
    /// then publishes the result on the main thread.
    func rescan() {
        if scanning { scanAgain = true; return }
        scanning = true
        io.async { [weak self] in
            let now = Store.screenshotLocation()
            let result = Store.scan(now)
            DispatchQueue.main.async { self?.apply(result, for: now) }
        }
    }

    private func apply(_ result: [Shot]?, for now: URL) {
        scanning = false
        // Follow the screenshot location if it was changed while NoCap is running.
        if now.path != dir.path {
            source?.cancel()
            source = nil
            dir = now
        }
        if let found = result {
            if source == nil { watch() }      // access is granted by now, so this can't block
            let wasDenied = denied
            denied = false
            let old = Set(shots.map(\.url))
            let added = scannedOnce && found.contains { !old.contains($0.url) }
            let first = !scannedOnce
            scannedOnce = true
            if found != shots || wasDenied || first {
                shots = found
                onChange?(added)
            }
        } else {
            let changed = !denied || !shots.isEmpty
            denied = true
            shots = []
            if changed { onChange?(false) }
        }
        if scanAgain { scanAgain = false; rescan() }
    }

    func daysLeft(_ shot: Shot) -> Int {
        let age = Date().timeIntervalSince(shot.created) / 86400
        return max(0, Int((Double(Store.keepDays) - age).rounded(.up)))
    }
}

// MARK: - Thumbnails

enum Thumbs {
    static let cache = NSCache<NSURL, CGImage>()

    static func load(_ url: URL, done: @escaping (CGImage?) -> Void) {
        if let hit = cache.object(forKey: url as NSURL) { done(hit); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var img: CGImage?
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 400,
                ]
                img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            }
            DispatchQueue.main.async {
                if let img { cache.setObject(img, forKey: url as NSURL) }
                done(img)
            }
        }
    }
}

// MARK: - Views

/// A label that never takes clicks.
final class Label: NSTextField {
    convenience init(_ text: String, size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) {
        self.init(labelWithString: text)
        font = .systemFont(ofSize: size, weight: weight)
        textColor = color
        isSelectable = false
        lineBreakMode = .byTruncatingTail
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The footer row of the folder. Clicking it opens the screenshots folder.
final class FooterView: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

final class ThumbView: NSView, NSDraggingSource {
    let shot: Shot
    weak var drawer: Drawer?
    private let imageLayer = CALayer()
    private var image: CGImage?
    private var down: NSPoint?
    private var dragged = false

    init(shot: Shot, frame: NSRect) {
        self.shot = shot
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        layer?.masksToBounds = true
        imageLayer.frame = bounds
        imageLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        layer?.addSublayer(imageLayer)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        loadImage()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func loadImage(retry: Bool = true) {
        Thumbs.load(shot.url) { [weak self] img in
            guard let self else { return }
            guard let img else {
                // Probably still being written. One more try.
                if retry { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.loadImage(retry: false) } }
                return
            }
            self.image = img
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.imageLayer.contents = img
            CATransaction.commit()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setHover(_ on: Bool) {
        layer?.borderWidth = on ? 2 : 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(on ? 0.95 : 0.25).cgColor
    }
    override func mouseEntered(with event: NSEvent) {
        setHover(true)
        drawer?.showHint(for: shot)
    }
    override func mouseExited(with event: NSEvent) {
        setHover(false)
        drawer?.showHint(for: nil)
    }

    override func mouseDown(with event: NSEvent) {
        down = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, !dragged else { return }
        let p = event.locationInWindow
        guard hypot(p.x - down.x, p.y - down.y) > 4 else { return }
        dragged = true
        let item = NSDraggingItem(pasteboardWriter: shot.url as NSURL)
        let ghost = image.map { NSImage(cgImage: $0, size: bounds.size) }
        item.setDraggingFrame(bounds, contents: ghost)
        drawer?.dragging = true
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { down = nil }
        guard down != nil, !dragged else { return }
        open()
    }

    // Copy only: dragging a shot out can never move the original.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        drawer?.dragging = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for (title, sel) in [("Open", #selector(open)), ("Copy", #selector(copyShot)),
                             ("Show in Finder", #selector(reveal))] {
            m.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self
        }
        return m
    }

    @objc func open() { NSWorkspace.shared.open(shot.url) }
    @objc func reveal() { NSWorkspace.shared.activateFileViewerSelecting([shot.url]) }
    @objc func copyShot() {
        let item = NSPasteboardItem()
        item.setString(shot.url.absoluteString, forType: .fileURL)
        if shot.url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: shot.url) {
            item.setData(data, forType: .png)
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
    }
}

/// The window's content view. Hovering it opens the drawer.
final class HoverView: NSView {
    weak var drawer: Drawer?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { drawer?.open() }
    override func menu(for event: NSEvent) -> NSMenu? { drawer?.appMenu() }
}

// MARK: - Drawer

final class Drawer: NSObject {
    let store = Store()
    var dragging = false

    private let panel: NSPanel
    private let root = HoverView()
    /// Tab and body: two pieces of Liquid Glass that read as one folder.
    private let folder = NSView(frame: NSRect(x: L.margin, y: L.closedY, width: L.folderW, height: L.folderH))
    private let tabGlass = NSGlassEffectView(frame: NSRect(x: L.tabX, y: L.bodyH - L.tabTuck, width: L.tabW, height: L.tabH + L.tabTuck))
    private let bodyGlass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: L.folderW, height: L.bodyH))
    private let grid = NSView(frame: NSRect(x: L.pad, y: L.foot + 4, width: L.gridW, height: L.gridH))
    private let footer = FooterView(frame: NSRect(x: 0, y: 0, width: L.folderW, height: L.foot + 2))
    private let tabLabel = Label("NoCap", weight: .semibold)
    private let footLeft = Label("", size: 10.5, color: .secondaryLabelColor)
    private let footRight = Label("", size: 10.5, weight: .medium)
    private let emptyLabel = Label("", size: 12.5, color: .secondaryLabelColor)

    private var thumbs: [URL: ThumbView] = [:]
    private var isOpen = false
    private var closing = false
    private var generation = 0
    private var exitTimer: Timer?
    private var outsideSince: Date?
    private let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    override init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: L.closedSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar           // after isFloatingPanel, which resets the level
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // Keep the drawer out of the screenshots it collects. NOCAP_VISIBLE=1 turns that off for testing.
        panel.sharingType = ProcessInfo.processInfo.environment["NOCAP_VISIBLE"] == "1" ? .readOnly : .none
        panel.ignoresMouseEvents = false   // set explicitly so the clear strip around the sliver still feels the hover
        panel.alphaValue = L.closedAlpha

        root.drawer = self
        panel.contentView = root
        root.addSubview(folder)

        // Tab
        tabGlass.cornerRadius = 11
        let tabContent = NSView(frame: tabGlass.bounds)
        tabLabel.frame = NSRect(x: 12, y: L.tabTuck + 4, width: L.tabW - 20, height: 15)
        tabContent.addSubview(tabLabel)
        tabGlass.contentView = tabContent
        folder.addSubview(tabGlass)

        // Body
        bodyGlass.cornerRadius = 20
        let bodyContent = NSView(frame: bodyGlass.bounds)
        bodyContent.addSubview(grid)

        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.frame = NSRect(x: 16, y: L.gridH / 2 - 30, width: L.gridW - 32, height: 60)
        grid.addSubview(emptyLabel)

        footLeft.frame = NSRect(x: L.pad + 2, y: 10, width: 200, height: 14)
        footRight.frame = NSRect(x: L.folderW - L.pad - 2 - 100, y: 10, width: 100, height: 14)
        footRight.alignment = .right
        footer.addSubview(footLeft)
        footer.addSubview(footRight)
        footer.onClick = { [weak self] in self?.showFolder() }
        bodyContent.addSubview(footer)

        bodyGlass.contentView = bodyContent
        folder.addSubview(bodyGlass)

        store.onChange = { [weak self] added in
            self?.reload()
            if added { self?.nudge() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(place),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        place()
        panel.orderFrontRegardless()
        store.start()
    }

    private var corner: NSPoint {
        (NSScreen.screens.first ?? NSScreen.main)?.frame.origin ?? .zero
    }

    @objc private func place() {
        let big = isOpen || closing
        panel.setFrame(NSRect(origin: corner, size: big ? L.openSize : L.closedSize), display: true)
    }

    // MARK: Content

    private func reload() {
        // Reuse the views of shots that are still shown, so an open menu or a hover survives a refresh.
        let shown = Array(store.shots.prefix(L.maxShots))
        let keep = Set(shown.map(\.url))
        for (url, view) in thumbs where !keep.contains(url) {
            view.removeFromSuperview()
            thumbs[url] = nil
        }
        for (i, shot) in shown.enumerated() {
            let col = CGFloat(i % L.cols), row = CGFloat(i / L.cols)
            let frame = NSRect(x: col * (L.cellW + L.gap),
                               y: L.gridH - L.cellH - row * (L.cellH + L.gap),
                               width: L.cellW, height: L.cellH)
            if let existing = thumbs[shot.url], existing.shot == shot {
                existing.frame = frame
            } else {
                thumbs[shot.url]?.removeFromSuperview()
                let v = ThumbView(shot: shot, frame: frame)
                v.drawer = self
                grid.addSubview(v)
                thumbs[shot.url] = v
            }
        }

        let total = store.shots.count
        let title = NSMutableAttributedString(string: "NoCap", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor])
        if total > 0 {
            title.append(NSAttributedString(string: "  \(total)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor]))
        }
        tabLabel.attributedStringValue = title

        if store.denied {
            emptyLabel.stringValue = "NoCap can't read \(store.dir.lastPathComponent). Allow it in System Settings, Privacy & Security, Files and Folders."
        } else {
            emptyLabel.stringValue = "Nothing from the last \(Store.keepDays) days.\nTake a screenshot."
        }
        emptyLabel.isHidden = !shown.isEmpty
        footRight.stringValue = total > shown.count ? "All \(total) in Finder" : "Open folder"
        showHint(for: nil)
    }

    func showHint(for shot: Shot?) {
        guard let shot else {
            footLeft.stringValue = "Here \(Store.keepDays) days. Trashed after \(Store.deleteDays)."
            return
        }
        let left = store.daysLeft(shot)
        footLeft.stringValue = "\(dates.string(from: shot.created)) · \(left) \(left == 1 ? "day" : "days") left here"
    }

    // MARK: Open and close

    func open() {
        guard !isOpen else { return }
        isOpen = true
        closing = false
        generation += 1
        place()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.38
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.35, 0.5, 1)   // a small bounce
            folder.animator().setFrameOrigin(NSPoint(x: L.margin, y: L.openY))
            panel.animator().alphaValue = 1
        }
        outsideSince = nil
        exitTimer?.invalidate()
        exitTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.checkMouse() }
        // Refresh after the animation has started, so a slow folder never delays the hover.
        DispatchQueue.main.async { [weak self] in self?.store.rescan() }
    }

    private func checkMouse() {
        guard isOpen, !dragging else { outsideSince = nil; return }
        if panel.frame.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) {
            outsideSince = nil
        } else if let t = outsideSince {
            if Date().timeIntervalSince(t) > 0.3 { close() }
        } else {
            outsideSince = Date()
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        closing = true
        generation += 1
        let g = generation
        exitTimer?.invalidate()
        exitTimer = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.26
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            folder.animator().setFrameOrigin(NSPoint(x: L.margin, y: L.closedY))
            panel.animator().alphaValue = L.closedAlpha
        }, completionHandler: { [weak self] in
            guard let self, g == self.generation else { return }
            self.closing = false
            self.place()
        })
    }

    /// A new screenshot landed: the sliver hops so you can see where it went.
    private func nudge() {
        guard !isOpen, !closing else { return }
        generation += 1
        let g = generation
        var f = NSRect(origin: corner, size: L.closedSize)
        f.size.height += 14
        panel.setFrame(f, display: true)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            folder.animator().setFrameOrigin(NSPoint(x: L.margin, y: L.closedY + 12))
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            guard let self, g == self.generation, !self.isOpen else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.folder.animator().setFrameOrigin(NSPoint(x: L.margin, y: L.closedY))
                self.panel.animator().alphaValue = L.closedAlpha
            }, completionHandler: { [weak self] in
                guard let self, g == self.generation, !self.isOpen else { return }
                self.place()
            })
        })
    }

    // MARK: Menu

    func appMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "Open Screenshots Folder", action: #selector(showFolder), keyEquivalent: "").target = self
        let login = m.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isOn ? .on : .off
        m.addItem(.separator())
        m.addItem(withTitle: "Quit NoCap", action: #selector(quit), keyEquivalent: "").target = self
        return m
    }

    @objc func showFolder() {
        if let newest = store.shots.first {
            NSWorkspace.shared.activateFileViewerSelecting([newest.url])
        } else {
            NSWorkspace.shared.open(store.dir)
        }
    }

    @objc private func toggleLogin() {
        LoginItem.set(!LoginItem.isOn)
        UserDefaults.standard.set(true, forKey: LoginItem.chosenKey)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

// MARK: - Open at login

/// Starts NoCap at login with a small launch agent in ~/Library/LaunchAgents.
/// On by default; the "Open at Login" menu item removes or restores it.
enum LoginItem {
    static let label = "local.nocap.NoCap.login"
    static let chosenKey = "loginChosen"
    static var plist: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isOn: Bool { FileManager.default.fileExists(atPath: plist.path) }

    static func set(_ on: Bool) {
        let fm = FileManager.default
        guard on else {
            try? fm.removeItem(at: plist)       // NoCap's own settings file, nothing else
            return
        }
        let app = Bundle.main.bundlePath
        guard app.hasSuffix(".app") else { return }
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-g", app],
            "RunAtLoad": true,
        ]
        do {
            try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plist, options: .atomic)
        } catch {
            NSLog("NoCap: could not set open at login: \(error.localizedDescription)")
        }
    }

    /// First run: turn it on. Later runs: keep the app path current, respect an unticked menu item.
    static func setUp() {
        let d = UserDefaults.standard
        if !d.bool(forKey: chosenKey) {
            try? SMAppService.mainApp.unregister()   // older builds used this; avoid a double entry
            set(true)
            d.set(true, forKey: chosenKey)
        } else if isOn {
            set(true)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var drawer: Drawer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One copy only. The older one (lower pid) stays, so two simultaneous launches can't both quit.
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier < me }) {
            NSApp.terminate(nil)
            return
        }
        LoginItem.setUp()
        drawer = Drawer()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
