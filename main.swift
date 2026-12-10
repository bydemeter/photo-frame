import AppKit
import CoreLocation
import ImageIO
import MapKit
import Photos
import ServiceManagement

// MARK: - Settings

enum Settings {
    static let d = UserDefaults.standard

    private static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }

    static var folders: [URL] {
        get { (d.stringArray(forKey: "folders") ?? []).map { URL(fileURLWithPath: $0) } }
        set { d.set(newValue.map { $0.path }, forKey: "folders") }
    }
    static var interval: Double {
        get { d.object(forKey: "interval") as? Double ?? 30 }
        set { d.set(newValue, forKey: "interval") }
    }
    static var shuffle: Bool { get { bool("shuffle", true) } set { d.set(newValue, forKey: "shuffle") } }
    static var fill: Bool { get { bool("fill", true) } set { d.set(newValue, forKey: "fill") } }
    static var style: Int {
        get { min(max(d.object(forKey: "style") as? Int ?? 1, 0), FrameView.styles.count - 1) }
        set { d.set(newValue, forKey: "style") }
    }
    /// "folders" | "photos" | "photos:favorites" | "photos:onthisday" | "photos:album:<localIdentifier>"
    static var source: String {
        get { d.string(forKey: "source") ?? "folders" }
        set { d.set(newValue, forKey: "source") }
    }
    static var frame: String? {
        get { d.string(forKey: "frame") }
        set { d.set(newValue, forKey: "frame") }
    }
    /// Photo area in pt² that the frame keeps while it changes shape (set by Frame Size or by resizing).
    static var baseArea: Double? {
        get { d.object(forKey: "baseArea") as? Double }
        set { d.set(newValue, forKey: "baseArea") }
    }
    static var adapt: Bool { get { bool("adapt", true) } set { d.set(newValue, forKey: "adapt") } }
    static var menuIcon: Bool { get { bool("menuIcon", false) } set { d.set(newValue, forKey: "menuIcon") } }
    static var onTop: Bool { get { bool("onTop", false) } set { d.set(newValue, forKey: "onTop") } }
    static var drift: Bool { get { bool("drift", true) } set { d.set(newValue, forKey: "drift") } }
    static var hoverDetails: Bool { get { bool("hoverDetails", true) } set { d.set(newValue, forKey: "hoverDetails") } }
    static var hideFromSharing: Bool { get { bool("hideFromSharing", true) } set { d.set(newValue, forKey: "hideFromSharing") } }
    /// 0 = off, 1 = evenings (8 pm – 7 am), 2 = with Dark Mode
    static var dimMode: Int {
        get { min(max(d.object(forKey: "dimMode") as? Int ?? 1, 0), 2) }
        set { d.set(newValue, forKey: "dimMode") }
    }
}

// MARK: - Photo metadata

struct PhotoInfo {
    var aspect: CGFloat?
    var date: Date?
    var coordinate: CLLocationCoordinate2D?
    var isFavorite = false
    var name: String?
}

private let exifDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy:MM:dd HH:mm:ss"
    return f
}()

/// Reads only the file header: displayed aspect (EXIF rotation applied), date taken, GPS, Finder "Favorite" tag.
func fileInfo(_ path: String) -> PhotoInfo {
    let url = URL(fileURLWithPath: path)
    var info = PhotoInfo()
    info.name = url.deletingPathExtension().lastPathComponent
    let so = [kCGImageSourceShouldCache: false] as CFDictionary
    if let src = CGImageSourceCreateWithURL(url as CFURL, so),
       let p = CGImageSourceCopyPropertiesAtIndex(src, 0, so) as? [CFString: Any] {
        if var w = p[kCGImagePropertyPixelWidth] as? Double, var h = p[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 {
            if let o = p[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
            info.aspect = CGFloat(w / h)
        }
        if let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            info.date = exifDateFormatter.date(from: s)
        }
        if info.date == nil, let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let s = tiff[kCGImagePropertyTIFFDateTime] as? String {
            info.date = exifDateFormatter.date(from: s)
        }
        if let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           var lat = g[kCGImagePropertyGPSLatitude] as? Double, var lon = g[kCGImagePropertyGPSLongitude] as? Double {
            if (g[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
            if (g[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
            info.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }
    let rv = try? url.resourceValues(forKeys: [.creationDateKey, .tagNamesKey])
    if info.date == nil { info.date = rv?.creationDate }
    info.isFavorite = (rv?.tagNames ?? []).contains("Favorite")
    return info
}

func assetInfo(_ a: PHAsset) -> PhotoInfo {
    var info = PhotoInfo()
    if a.pixelHeight > 0 { info.aspect = CGFloat(a.pixelWidth) / CGFloat(a.pixelHeight) }
    info.date = a.creationDate
    info.coordinate = a.location?.coordinate
    info.isFavorite = a.isFavorite
    return info
}

// MARK: - Playlist

enum Item {
    case file(String)
    case asset(PHAsset)
}

/// Holds only lightweight data (paths / a lazy PhotoKit fetch result + an index order).
final class Playlist {
    private var files: [String] = []
    private var assets: PHFetchResult<PHAsset>?
    private var order: [Int] = []
    private var idx = -1

    private(set) var count = 0
    /// Called once every photo has been shown (a good moment to look for new/deleted photos).
    var onCycleEnd: (() -> Void)?

    var current: Item? { item(at: idx) }
    private var currentIndex: Int? { order.indices.contains(idx) ? order[idx] : nil }

    private func item(at pos: Int) -> Item? {
        guard order.indices.contains(pos) else { return nil }
        let i = order[pos]
        if let assets { return i < assets.count ? .asset(assets.object(at: i)) : nil }
        return i < files.count ? .file(files[i]) : nil
    }

    // MARK: sources

    static let extensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp", "avif"]

    /// Scans folders off the main thread; hands back a sorted list without duplicates.
    static func scan(_ folders: [URL], completion: @escaping ([String]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            var found = Set<String>()
            for f in folders {
                guard let en = FileManager.default.enumerator(at: f, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for case let u as URL in en where extensions.contains(u.pathExtension.lowercased()) {
                    if u.path.contains(".photoslibrary/resources") { continue }
                    found.insert(u.standardizedFileURL.path)
                }
            }
            let sorted = found.sorted()
            DispatchQueue.main.async { completion(sorted) }
        }
    }

    /// Photos taken on today's month/day (± `days`) in any earlier year.
    static func onThisDay(widen days: Int) -> NSPredicate {
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day], from: Date())
        var subs: [NSPredicate] = []
        for y in 1980..<(c.year ?? 2026) {
            guard let d = cal.date(from: DateComponents(year: y, month: c.month, day: c.day)),
                  let start = cal.date(byAdding: .day, value: -days, to: cal.startOfDay(for: d)),
                  let end = cal.date(byAdding: .day, value: days + 1, to: cal.startOfDay(for: d)) else { continue }
            subs.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate))
        }
        return NSCompoundPredicate(orPredicateWithSubpredicates: subs)
    }

    static func fetch(source: String) -> PHFetchResult<PHAsset> {
        let base = NSPredicate(format: "mediaType == %d AND (mediaSubtypes & %d) == 0",   // photos only, no screenshots
                               PHAssetMediaType.image.rawValue, PHAssetMediaSubtype.photoScreenshot.rawValue)
        func options(_ extra: NSPredicate? = nil) -> PHFetchOptions {
            let o = PHFetchOptions()
            o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            o.predicate = extra.map { NSCompoundPredicate(andPredicateWithSubpredicates: [base, $0]) } ?? base
            return o
        }
        switch source {
        case "photos:favorites":
            return PHAsset.fetchAssets(with: options(NSPredicate(format: "favorite == YES")))
        case "photos:onthisday":
            for days in [0, 3, 7] {                      // today → this week → a wider window if nothing matches
                let r = PHAsset.fetchAssets(with: options(onThisDay(widen: days)))
                if r.count > 0 { return r }
            }
            return PHAsset.fetchAssets(with: options())
        default:
            if source.hasPrefix("photos:album:") {
                let id = String(source.dropFirst("photos:album:".count))
                if let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
                    return PHAsset.fetchAssets(in: col, options: options())
                }
                Settings.source = "photos"   // the album is gone: the whole library, and the menu says so
            }
            return PHAsset.fetchAssets(with: options())   // whole library (also the fallback if an album was deleted)
        }
    }

    /// Swap in fresh contents. If the photo on screen still exists it stays current, so nothing jumps.
    func setFiles(_ new: [String]) {
        var keep: Int?
        if case .file(let p)? = current { keep = new.firstIndex(of: p) }
        assets = nil
        files = new
        rebuild(keep: keep)
    }

    func setAssets(_ new: PHFetchResult<PHAsset>) {
        var keep: Int?
        if case .asset(let a)? = current {
            let i = new.index(of: a)
            if i != NSNotFound { keep = i }
        }
        files = []
        assets = new
        rebuild(keep: keep)
    }

    /// Fresh order. keep: index that stays the current photo. avoid: index that must not come up first.
    private func rebuild(keep: Int? = nil, avoid: Int? = nil) {
        let n = assets?.count ?? files.count
        count = n
        order = Array(0..<n)
        idx = -1
        if Settings.shuffle { order.shuffle() }
        if let keep, keep < n {
            if Settings.shuffle {
                if let p = order.firstIndex(of: keep) { order.swapAt(0, p) }
                idx = 0
            } else {
                idx = keep
            }
        } else if Settings.shuffle, let avoid, n > 1, order[0] == avoid {
            order.swapAt(0, n - 1)        // never show the same photo twice in a row
        }
    }

    func reshuffle() { rebuild(avoid: currentIndex) }

    /// Were photos added to or removed from the current Photos selection?
    func membershipChanged(in change: PHChange) -> Bool {
        guard let assets, let d = change.changeDetails(for: assets) else { return false }
        if !d.hasIncrementalChanges { return true }
        return (d.removedIndexes?.count ?? 0) > 0 || (d.insertedIndexes?.count ?? 0) > 0
    }

    func next() -> Item? {
        guard count > 0 else { return nil }
        idx += 1
        if idx >= count {
            rebuild(avoid: order.last)
            idx = 0
            if let cb = onCycleEnd { DispatchQueue.main.async(execute: cb) }
        }
        return item(at: idx)
    }

    func prev() -> Item? {
        guard count > 0 else { return nil }
        idx = idx <= 0 ? count - 1 : idx - 1
        return item(at: idx)
    }
}

/// Decodes a file straight to (roughly) the size it will be shown at, so RAM stays tiny.
func loadFile(_ path: String, target: CGSize, fill: Bool) -> CGImage? {
    let so = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, so) else { return nil }
    var maxPixel = 1600
    if let p = CGImageSourceCopyPropertiesAtIndex(src, 0, so) as? [CFString: Any],
       var w = p[kCGImagePropertyPixelWidth] as? Double, var h = p[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 {
        if let o = p[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        let s = fill ? max(target.width / w, target.height / h) : min(target.width / w, target.height / h)
        maxPixel = Int(ceil(max(w, h) * min(s * 1.08, 1)))    // +8 % headroom so the slow drift stays sharp
    }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 64),
        kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
}

// MARK: - Views

/// A view that never takes clicks, so drags/double-clicks/right-clicks reach the frame underneath.
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class HoverButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    convenience init(symbol: String, target: AnyObject, action: Selector) {
        self.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        self.target = target
        self.action = action
        setSymbol(symbol)
    }

    func setSymbol(_ name: String, tint: NSColor = .white, size: CGFloat = 11.5) {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        contentTintColor = tint
    }
}

/// Caption + small controls that fade in on hover.
final class HoverOverlay: NSView {
    let gradient = CAGradientLayer()
    let line1 = NSTextField(labelWithString: "")      // place (or the only line)
    let line2 = NSTextField(labelWithString: "")      // date, softer
    let pill = PassthroughView()
    var prev: HoverButton!, pause: HoverButton!, next: HoverButton!, heart: HoverButton!, trash: HoverButton!
    var onPrev: (() -> Void)?, onPause: (() -> Void)?, onNext: (() -> Void)?, onHeart: (() -> Void)?, onTrash: (() -> Void)?
    /// When the controls last became visible — the trash button ignores clicks right after that.
    var shownAt = Date.distantPast

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.masksToBounds = true
        gradient.colors = [NSColor.black.withAlphaComponent(0.55).cgColor, NSColor.black.withAlphaComponent(0).cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        layer!.addSublayer(gradient)

        let sh = NSShadow(); sh.shadowBlurRadius = 3; sh.shadowColor = NSColor.black.withAlphaComponent(0.5); sh.shadowOffset = .zero
        for l in [line1, line2] {
            l.lineBreakMode = .byClipping      // never "…": the layout makes room instead
            l.maximumNumberOfLines = 1
            l.shadow = sh
            addSubview(l)
        }
        line1.textColor = NSColor.white.withAlphaComponent(0.96)
        line2.textColor = NSColor.white.withAlphaComponent(0.75)

        pill.wantsLayer = true
        pill.layer!.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        pill.layer!.cornerRadius = 13
        addSubview(pill)
        prev = HoverButton(symbol: "chevron.left", target: self, action: #selector(tapPrev))
        pause = HoverButton(symbol: "pause.fill", target: self, action: #selector(tapPause))
        next = HoverButton(symbol: "chevron.right", target: self, action: #selector(tapNext))
        heart = HoverButton(symbol: "heart", target: self, action: #selector(tapHeart))
        trash = HoverButton(symbol: "trash", target: self, action: #selector(tapTrash))
        trash.toolTip = "Delete this photo…"
        for (b, name) in [(prev!, "Previous photo"), (pause!, "Pause"), (next!, "Next photo"), (heart!, "Favorite"), (trash!, "Delete photo")] {
            b.setAccessibilityLabel(name)
        }
        for b in [trash!, heart!, prev!, pause!, next!] { addSubview(b) }
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Only the buttons take clicks; everything else falls through to the frame (drag, double-click, menu).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0.5, !isHidden else { return nil }   // invisible controls never take clicks
        let v = super.hitTest(point)
        return v is HoverButton ? v : nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gradient.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(76, bounds.height * 0.5))
        CATransaction.commit()
        // [trash] [heart] · gap · [‹] [❚❚] [›]  — trash sits apart from navigation so it's never hit by mistake
        let b: CGFloat = 26, pad: CGFloat = 3, gap: CGFloat = 10
        let pw = b * 5 + pad * 2 + gap
        let pillRect = NSRect(x: bounds.width - pw - 10, y: 10, width: pw, height: b)
        pill.frame = pillRect
        for (i, btn) in [trash!, heart!, prev!, pause!, next!].enumerated() {
            let x = pillRect.minX + pad + CGFloat(i) * b + (i >= 2 ? gap : 0)
            btn.frame = NSRect(x: x, y: pillRect.minY, width: b, height: b)
        }
        layoutCaption(beside: pillRect)
    }

    func setCaption(_ first: String?, _ second: String?) {
        let a = first ?? "", b = second ?? ""
        guard a != line1.stringValue || b != line2.stringValue else { return }
        if alphaValue > 0.05 {                 // visible: soft swap instead of a jump
            for l in [line1, line2] {
                let t = CATransition(); t.type = .fade; t.duration = 0.2
                l.layer?.add(t, forKey: "text")
            }
        }
        line1.stringValue = a
        line2.stringValue = b
        needsLayout = true
    }

    /// Place + date, never truncated: beside the buttons if there's room, otherwise on their own row
    /// above the buttons, and only as a last resort a touch smaller.
    private func layoutCaption(beside pill: NSRect) {
        let lines = [line1, line2].filter { !$0.stringValue.isEmpty }
        guard !lines.isEmpty else { line1.isHidden = true; line2.isHidden = true; return }
        let left: CGFloat = 12
        let besideWidth = pill.minX - left - 10
        let fullWidth = bounds.width - left * 2

        func fonts(_ size: CGFloat) {
            line1.font = .systemFont(ofSize: size, weight: .semibold)
            line2.font = .systemFont(ofSize: size - 1, weight: .regular)
        }
        func widest() -> CGFloat { lines.map { ceil($0.intrinsicContentSize.width) }.max() ?? 0 }

        var size: CGFloat = 12
        fonts(size)
        var onOwnRow = widest() > besideWidth
        if onOwnRow {
            while widest() > fullWidth && size > 9 { size -= 0.5; fonts(size) }
        }
        // still too long even at the smallest size: hide the place (kept, so it returns if the frame grows)
        let dropPlace = widest() > fullWidth && lines.count == 2
        let shown: [NSTextField] = [line1, line2].filter { !$0.stringValue.isEmpty && !(dropPlace && $0 === line1) }
        onOwnRow = onOwnRow || shown.count == 0

        let heights = shown.map { $0.intrinsicContentSize.height }
        let block = heights.reduce(0, +)
        var y = onOwnRow ? pill.maxY + 6 : pill.midY - block / 2
        y += block
        for (l, h) in zip(shown, heights) {
            y -= h
            l.frame = NSRect(x: left, y: y, width: onOwnRow ? fullWidth : besideWidth, height: h)
        }
        line1.isHidden = line1.stringValue.isEmpty || dropPlace
        line2.isHidden = line2.stringValue.isEmpty
        // taller shade when the caption sits above the buttons, so the text stays readable
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gradient.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(onOwnRow ? 110 : 76, bounds.height * 0.6))
        CATransaction.commit()
    }

    @objc func tapPrev() { onPrev?() }
    @objc func tapPause() { onPause?() }
    @objc func tapNext() { onNext?() }
    @objc func tapHeart() { onHeart?() }
    @objc func tapTrash() {
        // only when the controls are fully visible and have been for a moment
        guard alphaValue > 0.95, Date().timeIntervalSince(shownAt) > 0.6 else { return }
        onTrash?()
    }
}

/// Which edges a resize drag moves.
struct ResizeEdge: OptionSet, Equatable {
    let rawValue: Int
    static let top = ResizeEdge(rawValue: 1), left = ResizeEdge(rawValue: 2)
    static let bottom = ResizeEdge(rawValue: 4), right = ResizeEdge(rawValue: 8)
    var isCorner: Bool { (contains(.left) || contains(.right)) && (contains(.top) || contains(.bottom)) }

    /// The system's own window-resize cursor for this edge or corner.
    var cursor: NSCursor {
        if #available(macOS 15, *) {
            let pos: NSCursor.FrameResizePosition
            switch self {
            case [.top, .left]: pos = .topLeft
            case [.top, .right]: pos = .topRight
            case [.bottom, .left]: pos = .bottomLeft
            case [.bottom, .right]: pos = .bottomRight
            case .top: pos = .top
            case .bottom: pos = .bottom
            case .left: pos = .left
            default: pos = .right
            }
            return NSCursor.frameResize(position: pos, directions: .all)
        }
        if isCorner { return .crosshair }
        return contains(.left) || contains(.right) ? .resizeLeftRight : .resizeUpDown
    }
}

/// Thin invisible strip along an edge (or a square in a corner) that resizes the frame when dragged.
/// It's its own view so macOS knows this area never moves the window.
final class ResizeHandle: NSView {
    let edge: ResizeEdge
    init(_ edge: ResizeEdge) { self.edge = edge; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let fv = superview as? FrameView, frame.contains(point) else { return nil }
        if fv.overlay.hitTest(point) is HoverButton { return nil }   // the hover buttons always win
        return self
    }
    override func mouseDown(with event: NSEvent) { (superview as? FrameView)?.beginResize(edge) }
}

final class FrameView: NSView {
    let photoView = PassthroughView()                 // clipped photo area inside the mat
    private let layersAB = [CALayer(), CALayer()]     // two layers → true crossfade, each drifts on its own
    private var active = 0
    private var showToken = 0
    let dimView = PassthroughView()
    let overlay = HoverOverlay(frame: .zero)
    let label = NSTextField(labelWithString: "Drop a folder here\nor right-click → Photo Source")
    var inset: CGFloat = 0 { didSet { needsLayout = true } }
    var hoverEnabled = true
    private(set) var hovering = false

    var onStep: ((Int) -> Void)?
    var onPause: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    var onFavorite: (() -> Void)?
    var onDelete: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onResize: ((ResizeEdge) -> Void)?
    /// Edge/corner under the pointer that a drag would resize ([] = none).
    private(set) var resizeZone: ResizeEdge = []
    var isResizing = false
    private let handles: [ResizeHandle] = [[.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right],
                                           .top, .bottom, .left, .right].map { ResizeHandle($0) }

    /// The photo currently on screen (for the delete confirmation thumbnail).
    var currentImage: CGImage? {
        guard let c = layersAB[active].contents else { return nil }
        return (c as! CGImage)
    }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }   // fixed: macOS caches the draggable area
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.masksToBounds = true

        photoView.wantsLayer = true
        photoView.layer!.masksToBounds = true
        for l in layersAB {
            l.contentsGravity = .resizeAspectFill
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            photoView.layer!.addSublayer(l)
        }
        addSubview(photoView)

        dimView.wantsLayer = true
        dimView.layer!.backgroundColor = NSColor.black.cgColor
        dimView.alphaValue = 0
        addSubview(dimView)

        overlay.onPrev = { [weak self] in self?.onStep?(-1) }
        overlay.onNext = { [weak self] in self?.onStep?(1) }
        overlay.onPause = { [weak self] in self?.onPause?() }
        overlay.onHeart = { [weak self] in self?.onFavorite?() }
        overlay.onTrash = { [weak self] in self?.onDelete?() }
        addSubview(overlay)

        for h in handles { addSubview(h) }               // on top of everything else

        label.alignment = .center
        label.textColor = NSColor(white: 0.55, alpha: 1)
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.maximumNumberOfLines = 2
        addSubview(label)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHover(true); updateZone(event) }
    override func mouseExited(with event: NSEvent) {
        setHover(false)
        if !isResizing { setZone([]) }
    }
    override func mouseMoved(with event: NSEvent) { updateZone(event) }

    // MARK: resize handles

    /// Edge band and corner squares (in points) where a drag resizes instead of moving the frame.
    static let edgeBand: CGFloat = 10, cornerSize: CGFloat = 24

    func zone(at p: NSPoint) -> ResizeEdge {
        let b = bounds
        guard b.contains(p) else { return [] }
        // the hover buttons always win
        if let hit = overlay.hitTest(convert(p, to: overlay.superview)), hit is HoverButton { return [] }
        let l = p.x - b.minX, r = b.maxX - p.x, bo = p.y - b.minY, t = b.maxY - p.y
        let c = min(FrameView.cornerSize, b.width / 4, b.height / 4)
        if min(l, r) < c && min(bo, t) < c {
            return [l < r ? .left : .right, bo < t ? .bottom : .top]
        }
        var z: ResizeEdge = []
        if l < FrameView.edgeBand { z.insert(.left) } else if r < FrameView.edgeBand { z.insert(.right) }
        if bo < FrameView.edgeBand { z.insert(.bottom) } else if t < FrameView.edgeBand { z.insert(.top) }
        return z
    }

    private func updateZone(_ event: NSEvent) {
        guard !isResizing else { return }
        setZone(zone(at: convert(event.locationInWindow, from: nil)))
    }

    /// Only touches the cursor if this frame set a resize cursor — never another app's cursor.
    func clearResizeZone() { if !resizeZone.isEmpty { setZone([]) } }

    func beginResize(_ edge: ResizeEdge) {
        setZone(edge)
        onResize?(edge)
    }

    /// Same geometry as zone(at:): corner squares, and edge bands between them.
    private func layoutHandles() {
        let b = bounds, e = FrameView.edgeBand
        let c = min(FrameView.cornerSize, b.width / 4, b.height / 4)
        for h in handles {
            let z = h.edge
            if z.isCorner {
                h.frame = NSRect(x: z.contains(.left) ? 0 : b.width - c, y: z.contains(.bottom) ? 0 : b.height - c, width: c, height: c)
            } else if z == .left || z == .right {
                h.frame = NSRect(x: z == .left ? 0 : b.width - e, y: c, width: e, height: max(b.height - 2 * c, 0))
            } else {
                h.frame = NSRect(x: c, y: z == .bottom ? 0 : b.height - e, width: max(b.width - 2 * c, 0), height: e)
            }
        }
    }

    private func setZone(_ z: ResizeEdge) {
        resizeZone = z
        // set every move: the system may have changed it in between
        if z.isEmpty { if NSCursor.current != NSCursor.arrow { NSCursor.arrow.set() } } else { z.cursor.set() }
    }

    func setHover(_ on: Bool) {
        hovering = on
        let show = on && hoverEnabled && label.isHidden
        if show && overlay.alphaValue < 0.05 { overlay.shownAt = Date() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = show ? 0.25 : 0.4
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
            overlay.animator().alphaValue = show ? 1 : 0
        }
        onHover?(on)
    }


    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: inset, dy: inset)
        photoView.frame = r
        overlay.frame = r
        dimView.frame = bounds
        layoutHandles()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? 2
        for l in layersAB { l.frame = photoView.bounds; l.contentsScale = scale }
        CATransaction.commit()
        let s = label.sizeThatFits(NSSize(width: bounds.width - 20, height: 100))
        label.frame = NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }

    func apply(style: Int, fill: Bool) {
        let s = FrameView.styles[style]
        inset = s.inset
        layer!.backgroundColor = s.color.cgColor
        layer!.cornerRadius = s.radius
        let inner: CGFloat = s.inset > 0 ? 2 : s.radius
        photoView.layer!.cornerRadius = inner
        overlay.layer!.cornerRadius = inner
        for l in layersAB { l.contentsGravity = fill ? .resizeAspectFill : .resizeAspect }
        needsLayout = true
    }

    static let styles: [(name: String, inset: CGFloat, color: NSColor, radius: CGFloat)] = [
        ("Borderless", 0, NSColor(white: 0.07, alpha: 1), 12),
        ("White mat", 14, NSColor(white: 0.97, alpha: 1), 6),
        ("Black mat", 14, NSColor(white: 0.04, alpha: 1), 6),
        ("Warm mat", 14, NSColor(red: 0.93, green: 0.89, blue: 0.82, alpha: 1), 6),
    ]

    /// New photo: dissolve over the old one, then let it drift slowly.
    func show(_ image: CGImage, drift: Bool, driftDuration: Double, photoSize: CGSize? = nil) {
        let wasEmpty = !label.isHidden
        label.isHidden = true
        let incoming = layersAB[1 - active], outgoing = layersAB[active]
        active = 1 - active
        showToken += 1
        let token = showToken

        CATransaction.begin(); CATransaction.setDisableActions(true)
        // fast stepping: the photo being replaced may itself still be fading in — make it solid so the mat never shows through
        if outgoing.animation(forKey: "fadeIn") != nil {
            outgoing.removeAnimation(forKey: "fadeIn")
            outgoing.opacity = 1
        }
        incoming.removeAllAnimations()
        incoming.transform = CATransform3DIdentity
        incoming.contents = image
        incoming.opacity = 1
        incoming.removeFromSuperlayer()
        photoView.layer!.insertSublayer(incoming, above: outgoing)
        CATransaction.commit()

        let ease = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.8; fade.timingFunction = ease
        incoming.add(fade, forKey: "fadeIn")

        if drift {
            // the size the photo will have once the frame has reshaped, so the drift never reveals an edge
            let w = photoSize?.width ?? photoView.bounds.width, h = photoSize?.height ?? photoView.bounds.height
            let s: CGFloat = 1.07
            let dx = CGFloat.random(in: -1...1) * w * 0.025, dy = CGFloat.random(in: -1...1) * h * 0.025
            let zoomed = CATransform3DConcat(CATransform3DMakeScale(s, s, 1), CATransform3DMakeTranslation(dx, dy, 0))
            let zoomIn = Bool.random()
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: zoomIn ? CATransform3DIdentity : zoomed)
            a.toValue = NSValue(caTransform3D: zoomIn ? zoomed : CATransform3DIdentity)
            a.duration = driftDuration
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)   // smooth but light on GPU
            incoming.add(a, forKey: "drift")
        }

        // once the new photo is fully in, fade away the old one (matters in Fit mode) and free its memory
        if wasEmpty { setHover(hovering) }   // pointer already on the frame when the first photo arrives

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, token == self.showToken else { return }
            let out = CABasicAnimation(keyPath: "opacity")
            out.fromValue = 1; out.toValue = 0; out.duration = 0.35
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, token == self.showToken else { return }
                outgoing.removeAllAnimations()
                outgoing.contents = nil
            }
            outgoing.opacity = 0
            outgoing.add(out, forKey: "fadeOut")
            CATransaction.commit()
        }
    }

    /// Turn the slow drift off right away: glide from wherever it is back to the still photo.
    func stopDrift() {
        let l = layersAB[active]
        guard l.animation(forKey: "drift") != nil else { return }
        let now = l.presentation()?.transform ?? CATransform3DIdentity
        l.removeAnimation(forKey: "drift")
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: now)
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = 1.2
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.transform = CATransform3DIdentity
        l.add(a, forKey: "settle")
        CATransaction.commit()
    }

    /// Same photo, new decode (sharper after a resize, or Fill ↔ Whole Photo): a quick soft dissolve.
    func replace(_ image: CGImage) {
        let l = layersAB[active]
        let t = CATransition()
        t.type = .fade
        t.duration = 0.25
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.add(t, forKey: "replace")
        l.contents = image
        CATransaction.commit()
    }

    /// Re-check whether the pointer is over the frame (after it moved/reshaped under a still pointer).
    func syncHover() {
        guard let w = window else { return }
        let inside = bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
        if inside != hovering { setHover(inside) }
        if !inside { clearResizeZone() }
    }

    func showEmpty(_ text: String? = nil) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in layersAB { l.removeAllAnimations(); l.contents = nil }
        CATransaction.commit()
        if let text { label.stringValue = text }
        label.isHidden = false
        overlay.alphaValue = 0
        needsLayout = true
    }

    func setDim(_ amount: CGFloat, animated: Bool) {
        guard abs(dimView.alphaValue - amount) > 0.01 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 2.5
                dimView.animator().alphaValue = amount
            }
        } else {
            dimView.alphaValue = amount
        }
    }

    func setCaption(_ first: String?, _ second: String?) { overlay.setCaption(first, second) }
    func setFavorite(_ on: Bool) { overlay.heart.setSymbol(on ? "heart.fill" : "heart", tint: on ? NSColor.systemPink : .white) }
    func setPaused(_ on: Bool) { overlay.pause.setSymbol(on ? "play.fill" : "pause.fill") }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onStep?(1) } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 124: onStep?(1)
        case 123: onStep?(-1)
        case 49: onPause?()
        default: super.keyDown(with: event)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

/// Round, Control Center–style background that adapts to light/dark menus.
final class CircleBackground: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.cornerRadius = bounds.height / 2
    }
}

/// Slim header at the top of the menu: title + what's playing.
final class MenuHeaderView: NSView {
    let title = NSTextField(labelWithString: "Photo Frame")
    let subtitle = NSTextField(labelWithString: "")
    var leftInset: CGFloat = MenuMetrics.textInset

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 48))
        autoresizingMask = [.width]
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        subtitle.font = .systemFont(ofSize: 11.5)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        addSubview(title)
        addSubview(subtitle)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width - leftInset - MenuMetrics.rightInset
        title.frame = NSRect(x: leftInset, y: bounds.height - 24, width: w, height: 17)
        subtitle.frame = NSRect(x: leftInset, y: bounds.height - 41, width: w, height: 15)
    }
}

enum MenuMetrics {
    static let textInset: CGFloat = 14      // where menu text starts (no checkmark column)
    static let checkInset: CGFloat = 28     // ...in submenus that show checkmarks
    static let rightInset: CGFloat = 16     // lines up with separators
}

/// A menu row with the title on the left and a small switch on the right — nothing shifts when it's turned off.
final class SwitchRow: NSView {
    let label: NSTextField
    let toggle = NSSwitch()
    let inset: CGFloat
    var onChange: ((Bool) -> Void)?

    init(_ title: String, on: Bool, inset: CGFloat, onChange: @escaping (Bool) -> Void) {
        label = NSTextField(labelWithString: title)
        self.inset = inset
        self.onChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        autoresizingMask = [.width]
        label.font = .menuFont(ofSize: 0)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        toggle.controlSize = .mini
        toggle.state = on ? .on : .off
        toggle.target = self
        toggle.action = #selector(changed)
        addSubview(toggle)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: inset + label.intrinsicContentSize.width + 24 + toggle.intrinsicContentSize.width + MenuMetrics.rightInset, height: 24)
    }

    override func layout() {
        super.layout()
        let ts = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: bounds.width - MenuMetrics.rightInset - ts.width, y: (bounds.height - ts.height) / 2, width: ts.width, height: ts.height)
        let lh = label.intrinsicContentSize.height
        label.frame = NSRect(x: inset, y: (bounds.height - lh) / 2, width: toggle.frame.minX - inset - 8, height: lh)
    }

    // clicking anywhere on the row flips the switch
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        toggle.state = toggle.state == .on ? .off : .on
        changed()
    }
    @objc func changed() { onChange?(toggle.state == .on) }
}

final class FramePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, PHPhotoLibraryChangeObserver {
    var panel: FramePanel!
    var frameView: FrameView!
    var statusItem: NSStatusItem?
    let menu = NSMenu()
    let playlist = Playlist()
    var timer: Timer?
    var dimTimer: Timer?
    var paused = false
    var screensAsleep = false
    var menuOpen = false
    var resizing = false                 // the user is dragging an edge/corner                 // the slideshow holds still while the menu is open
    var generation = 0
    var photoRequest = PHInvalidImageRequestID
    var lastChange = Date.distantPast
    var saveWork: DispatchWorkItem?
    var lockedAspect: CGFloat?           // window w/h; enforced only during manual resizing
    var baseArea: CGFloat = 114_000      // photo area (pt²) kept constant while the frame changes shape
    var loadID = 0                       // ignores results of superseded source switches
    var refreshID = 0                    // ignores results of superseded quiet refreshes
    var loading = false                  // a photo is being decoded/downloaded (the playlist already points at it)
    var loadingDir = 0                   // ...reached by stepping this way
    var lastRefresh = Date()
    var revealed = false

    // the photo currently on screen (not the one being loaded)
    var shownItem: Item?
    var shownInfo: PhotoInfo?
    var geocoding = false                // one place lookup at a time
    var placeCache: [String: String] = [:]

    static let emptyFolders = "Drop a folder here\nor right-click → Photo Source"

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindow()
        updateStatusItem()
        applyAppearance()
        baseArea = CGFloat(Settings.baseArea ?? Double(max(photoArea(panel.frame), 40_000)))
        applyFrame(panel.frame)
        observeSystem()
        updateDim(animated: false)
        playlist.onCycleEnd = { [weak self] in self?.refreshSource() }
        reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.fadeIn() }   // never stay invisible
    }

    /// Fades the frame in the first time there is something to show.
    func fadeIn() {
        guard !revealed else { return }
        revealed = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.6
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            panel.animator().alphaValue = 1
        }
    }

    func applicationWillTerminate(_ notification: Notification) { saveFrameNow() }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    // MARK: Window & position

    static let defaultSize = NSSize(width: 420, height: 320)

    func buildWindow() {
        let size = AppDelegate.defaultSize
        panel = FramePanel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 200, height: 140)   // the hover controls always fit
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.delegate = self

        frameView = FrameView(frame: NSRect(origin: .zero, size: size))
        frameView.onStep = { [weak self] d in self?.step(d) }
        frameView.onPause = { [weak self] in self?.togglePause() }
        frameView.onDrop = { [weak self] urls in self?.setFolders(urls) }
        frameView.onFavorite = { [weak self] in self?.toggleFavorite() }
        frameView.onDelete = { [weak self] in self?.confirmDelete() }
        frameView.onResize = { [weak self] z in self?.resize(from: z) }
        frameView.onHover = { [weak self] on in if on { self?.updateCaption(lookUpPlace: true) } }
        frameView.menu = menu
        panel.contentView = frameView
        menu.delegate = self

        restoreFrame()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
    }

    func isOnScreen(_ r: NSRect) -> Bool {
        NSScreen.screens.contains { s in
            let i = s.visibleFrame.intersection(r)
            return !i.isNull && i.width * i.height >= r.width * r.height * 0.5
        }
    }

    func restoreFrame() {
        if let str = Settings.frame {
            let r = NSRectFromString(str)
            if r.width >= 120, r.height >= 90, isOnScreen(r) {
                panel.setFrame(r, display: false)
                return
            }
        }
        placeDefault()
    }

    /// Bottom-right corner of the main screen, keeping the current size and shape.
    func placeDefault() {
        guard let v = NSScreen.main?.visibleFrame else { return }
        var size = panel.frame.size
        let k = min(1, v.width * 0.9 / size.width, v.height * 0.9 / size.height)
        size = NSSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        panel.setFrame(NSRect(x: v.maxX - size.width - 40, y: v.minY + 40, width: size.width, height: size.height), display: true)
    }

    func saveFrameNow() {
        saveWork?.cancel()
        if let p = panel { Settings.frame = NSStringFromRect(p.frame); Settings.d.synchronize() }
    }

    func saveFrameSoon() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveFrameNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func windowDidMove(_ notification: Notification) { saveFrameSoon() }

    /// Moved to a display with a different pixel density: decode the photo again so it stays sharp.
    func windowDidChangeBackingProperties(_ notification: Notification) {
        frameView.needsLayout = true
        step(0, reshape: false)
    }

    func windowDidResize(_ notification: Notification) {
        panel.invalidateShadow()
        saveFrameSoon()
    }

    /// The user finished dragging an edge: remember that size and re-decode the photo sharply for it.
    func windowDidEndLiveResize(_ notification: Notification) { finishResize() }

    func finishResize() {
        baseArea = max(photoArea(panel.frame), 40_000)
        Settings.baseArea = Double(baseArea)
        saveFrameNow()
        step(0, reshape: false)
    }

    /// Drag-to-resize from an edge or corner. Keeps the photo's shape (when the frame adapts to photos),
    /// holds the opposite edge still, and stays within the screen.
    func resize(from z: ResizeEdge) {
        resizing = true
        frameView.isResizing = true
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; frameView.overlay.animator().alphaValue = 0 }   // controls step aside
        let start = NSEvent.mouseLocation, f0 = panel.frame
        let aspect: CGFloat? = Settings.adapt ? f0.width / f0.height : nil
        let vis = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
        let minW = panel.minSize.width, minH = panel.minSize.height
        let horiz = z.contains(.left) || z.contains(.right), vert = z.contains(.top) || z.contains(.bottom)
        // room to grow before hitting the screen edge on the moving side(s)
        let maxW0 = z.contains(.left) ? f0.maxX - vis.minX : z.contains(.right) ? vis.maxX - f0.minX : vis.width
        let maxH0 = z.contains(.bottom) ? f0.maxY - vis.minY : z.contains(.top) ? vis.maxY - f0.minY : vis.height
        // a frame that already pokes past the screen edge may keep its size (and never snaps below the minimum)
        let maxW = max(maxW0, f0.width, minW), maxH = max(maxH0, f0.height, minH)

        let diag = f0.width * f0.width + f0.height * f0.height
        var last = f0
        var done = false
        while !done, let first = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            // catch up: only the newest pointer position matters, so the frame never lags behind
            var e = first
            while e.type == .leftMouseDragged,
                  let more = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .eventTracking, dequeue: true) { e = more }
            if e.type == .leftMouseUp { done = true }
            let m = NSEvent.mouseLocation
            let dx = m.x - start.x, dy = m.y - start.y
            var w = f0.width + (z.contains(.right) ? dx : z.contains(.left) ? -dx : 0)
            var h = f0.height + (z.contains(.top) ? dy : z.contains(.bottom) ? -dy : 0)
            if let a = aspect {
                if horiz && vert {             // corner: project the pointer onto the frame's diagonal — no jumps
                    let k = (w * f0.width + h * f0.height) / diag
                    w = f0.width * k; h = f0.height * k
                } else if horiz { h = w / a } else { w = h * a }
                let grow = max(minW / w, minH / h, 1)
                w *= grow; h *= grow
                let shrink = min(maxW / w, maxH / h, 1)
                w *= shrink; h *= shrink
            } else {
                w = min(max(w, minW), maxW); h = min(max(h, minH), maxH)
            }
            w = w.rounded(); h = h.rounded()
            // the fixed edges stay exactly where they were (no 1-px wobble)
            let x = z.contains(.left) ? f0.maxX - w : z.contains(.right) ? f0.minX : (f0.midX - w / 2).rounded()
            let y = z.contains(.bottom) ? f0.maxY - h : z.contains(.top) ? f0.minY : (f0.midY - h / 2).rounded()
            let f = NSRect(x: x, y: y, width: w, height: h)
            if f != last {
                CATransaction.begin(); CATransaction.setDisableActions(true)   // photo follows the frame, no lag
                panel.setFrame(f, display: true)
                CATransaction.commit()
                last = f
            }
            z.cursor.set()
        }

        resizing = false
        frameView.isResizing = false
        lockedAspect = Settings.adapt ? panel.frame.width / panel.frame.height : nil
        let inside = panel.frame.contains(NSEvent.mouseLocation)
        frameView.setHover(inside)
        if !inside { frameView.clearResizeZone() }
        finishResize()
    }

    func photoArea(_ f: NSRect) -> CGFloat {
        let i = FrameView.styles[Settings.style].inset
        return max(f.width - 2 * i, 1) * max(f.height - 2 * i, 1)
    }

    /// Frame to use for a photo with the given aspect ratio, plus the pixel size to decode it at.
    func layout(for ar: CGFloat?, reshape: Bool) -> (frame: NSRect, pixels: CGSize) {
        let i = frameView.inset
        var f = panel.frame
        if Settings.adapt, reshape, let ar, ar > 0 {
            let a = min(max(ar, 0.45), 2.2)
            let vis = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var pw = sqrt(baseArea * a), ph = sqrt(baseArea / a)
            let k = min(1, (vis.width * 0.9 - 2 * i) / pw, (vis.height * 0.9 - 2 * i) / ph)
            pw *= k; ph *= k
            let W = max(pw + 2 * i, panel.minSize.width), H = max(ph + 2 * i, panel.minSize.height)
            f = NSRect(x: f.midX - W / 2, y: f.midY - H / 2, width: W, height: H)
            f.origin.x = min(max(f.origin.x, vis.minX), vis.maxX - W)
            f.origin.y = min(max(f.origin.y, vis.minY), vis.maxY - H)
        }
        let s = panel.backingScaleFactor
        let r = f.insetBy(dx: i, dy: i)
        return (f, CGSize(width: max(r.width, 1) * s, height: max(r.height, 1) * s))
    }

    func applyFrame(_ f: NSRect) {
        // the user is holding the frame (dragging it): don't pull it out from under them — next photo fixes the shape
        if resizing || (NSEvent.pressedMouseButtons & 1 != 0 && panel.frame.contains(NSEvent.mouseLocation)) { return }
        lockedAspect = Settings.adapt ? f.width / f.height : nil
        let c = panel.frame
        guard abs(f.width - c.width) > 1 || abs(f.height - c.height) > 1 || abs(f.minX - c.minX) > 1 || abs(f.minY - c.minY) > 1 else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.8                                                              // same length as the crossfade
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.2, 1)   // gentle ease-out, like system windows
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(f, display: true)
        } completionHandler: { [weak self] in
            self?.frameView.syncHover()   // the frame moved under a still pointer
        }
    }

    /// Manual resizing keeps the current photo's shape.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard panel.inLiveResize, let r = lockedAspect else { return frameSize }
        let cur = panel.frame.size
        if abs(frameSize.width - cur.width) >= abs(frameSize.height - cur.height) {
            return NSSize(width: frameSize.width, height: (frameSize.width / r).rounded())
        }
        return NSSize(width: (frameSize.height * r).rounded(), height: frameSize.height)
    }

    func applyAppearance() {
        frameView.apply(style: Settings.style, fill: Settings.fill)
        frameView.hoverEnabled = Settings.hoverDetails
        let desktop = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        panel.level = Settings.onTop ? .floating : NSWindow.Level(rawValue: desktop)
        panel.sharingType = Settings.hideFromSharing ? .none : .readOnly   // invisible in screen shares & screenshots
        panel.invalidateShadow()
    }

    func updateStatusItem() {
        if Settings.menuIcon {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let img = NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: "Photo Frame")
            img?.isTemplate = true
            item.button?.image = img
            item.menu = menu
            statusItem = item
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: System events

    func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false
            self?.updateDim(animated: false)
            self?.scheduleDimBoundary()
            self?.refreshIfStale()
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            guard let self, self.panel.occlusionState.contains(.visible) else { return }
            self.refreshIfStale()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if !self.isOnScreen(self.panel.frame) { self.placeDefault() }
        }
        NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.updateDim(animated: true); self?.scheduleDimBoundary()
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            if Settings.source == "photos:onthisday" { self?.reload() }
        }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.updateDim(animated: true) }
        }
        scheduleDimBoundary()
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in self?.updateDim(animated: true) }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        dimTimer = t
    }

    var isVisibleNow: Bool { !screensAsleep }

    /// Photo changes pause while the screen sleeps; catch up on wake or when the frame comes back into view.
    func refreshIfStale() {
        if isVisibleNow, !paused, !menuOpen, playlist.count > 1, Date().timeIntervalSince(lastChange) >= Settings.interval { step(1) }
    }

    var dimBoundaryTimer: Timer?

    /// A one-off timer for the next 8 pm or 7 am, so evening dimming starts right on time.
    func scheduleDimBoundary() {
        dimBoundaryTimer?.invalidate()
        let cal = Calendar.current, now = Date()
        let next = [20, 7].compactMap {
            cal.nextDate(after: now, matching: DateComponents(hour: $0, minute: 0, second: 0), matchingPolicy: .nextTime)
        }.min()
        guard let next else { return }
        let t = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            self?.updateDim(animated: true)
            self?.scheduleDimBoundary()
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        dimBoundaryTimer = t
    }

    /// Softly dims the frame at night so it's never the brightest thing on the desk.
    func updateDim(animated: Bool) {
        let dim: Bool
        switch Settings.dimMode {
        case 1:
            let h = Calendar.current.component(.hour, from: Date())
            dim = h >= 20 || h < 7
        case 2:
            dim = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        default:
            dim = false
        }
        frameView.setDim(dim ? 0.38 : 0, animated: animated)
    }

    // MARK: Slideshow

    func reload() {
        generation += 1
        loading = false
        loadID += 1
        refreshID += 1                   // a quiet refresh still in flight belongs to the old source
        libraryChangeWork?.cancel()
        let id = loadID
        cancelPhotoRequest()
        lastRefresh = Date()
        let src = Settings.source
        if src.hasPrefix("photos") {
            ensurePhotosAccess { [weak self] ok in
                guard let self, id == self.loadID else { return }
                guard ok else { Settings.source = "folders"; self.reload(); return }
                self.observeLibrary()
                self.playlist.setAssets(Playlist.fetch(source: src))
                self.afterLoad()
            }
        } else {
            Playlist.scan(Settings.folders) { [weak self] files in
                guard let self, id == self.loadID else { return }
                self.playlist.setFiles(files)
                self.afterLoad()
            }
        }
    }

    /// Quietly picks up photos that were added or deleted, without interrupting the slideshow.
    func refreshSource() {
        refreshID += 1
        let rid = refreshID, lid = loadID
        lastRefresh = Date()
        let src = Settings.source
        let apply: () -> Void = { [weak self] in
            guard let self else { return }
            let wasEmpty = self.shownItem == nil && !self.loading
            let wasSmall = self.timerIsRescan
            if wasEmpty, self.playlist.count > 0 { self.step(1) }
            if self.playlist.count == 0 { self.showEmptyState() }
            // 0–1 photos ⇄ a real slideshow: switch between the slow rescan and the slideshow timer
            if wasSmall != (self.playlist.count <= 1) || self.timer == nil { self.restartTimer() }
        }
        if src.hasPrefix("photos") {
            let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard st == .authorized || st == .limited else { return }
            playlist.setAssets(Playlist.fetch(source: src))
            apply()
        } else {
            Playlist.scan(Settings.folders) { [weak self] files in
                guard let self, rid == self.refreshID, lid == self.loadID, src == Settings.source else { return }
                self.playlist.setFiles(files)
                apply()
            }
        }
    }

    func afterLoad() {
        if playlist.count == 0 {
            showEmptyState()
            restartTimer()
            fadeIn()
        } else {
            step(1)
        }
    }

    func showEmptyState() {
        shownItem = nil
        shownInfo = nil
        frameView.showEmpty(Settings.source.hasPrefix("photos") ? "No photos found" : AppDelegate.emptyFolders)
    }

    func ensurePhotosAccess(_ done: @escaping (Bool) -> Void) {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            done(true)
        case .notDetermined:
            NSApp.activate(ignoringOtherApps: true)
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                DispatchQueue.main.async { done(status == .authorized || status == .limited) }
            }
        default:
            let a = NSAlert()
            a.messageText = "Photo Frame can't read your Photos library"
            a.informativeText = "Allow access in System Settings → Privacy & Security → Photos, then choose the Photos source again."
            a.addButton(withTitle: "Open System Settings")
            a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn,
               let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                NSWorkspace.shared.open(u)
            }
            done(false)
        }
    }

    private var observingLibrary = false
    func observeLibrary() {
        guard !observingLibrary else { return }
        observingLibrary = true
        PHPhotoLibrary.shared().register(self)
    }

    func cancelPhotoRequest() {
        if photoRequest != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(photoRequest)
            photoRequest = PHInvalidImageRequestID
        }
    }

    /// dir: 1 = next, -1 = previous, 0 = redisplay the current photo.
    /// reshape: let the frame change shape to fit the photo (default: only when moving to another photo).
    func step(_ dir: Int, attempt: Int = 0, reshape: Bool? = nil) {
        let item: Item?
        switch dir {
        case 0: item = playlist.current
        case 1...: item = playlist.next()
        default: item = playlist.prev()
        }
        // a redisplay while the next photo is still on its way would show that photo without a transition:
        // let the pending load finish instead (it already uses the latest size and style)
        if dir == 0 && loading { return }
        guard let item else {
            if playlist.count == 0 { showEmptyState() }
            return
        }
        if dir != 0 { restartTimer() }
        generation += 1
        let gen = generation
        cancelPhotoRequest()
        let reshape = reshape ?? (dir != 0)
        let fill = Settings.fill

        loading = true
        loadingDir = dir
        let deliver: (CGImage?, NSRect, PhotoInfo) -> Void = { [weak self] img, frame, info in
            guard let self, gen == self.generation else { return }
            self.loading = false
            if let img {
                var frame = frame
                if reshape, Settings.adapt, img.height > 0 {   // edited/cropped photos: trust the real pixels
                    frame = self.layout(for: CGFloat(img.width) / CGFloat(img.height), reshape: true).frame
                } else if !(reshape && Settings.adapt) {
                    frame = self.panel.frame                     // never pull the frame back to where it was when loading began
                }
                self.applyFrame(frame)
                if dir == 0 {
                    self.frameView.replace(img)
                } else {
                    self.lastChange = Date()
                    let i = self.frameView.inset
                    self.frameView.show(img, drift: Settings.drift && Settings.fill,
                                        driftDuration: min(max(Settings.interval + 1, 10), 45),
                                        photoSize: frame.insetBy(dx: i, dy: i).size)
                }
                self.shownItem = item
                self.shownInfo = info
                self.frameView.setFavorite(info.isFavorite)
                self.updateCaption(lookUpPlace: self.frameView.hovering)
                self.fadeIn()
            } else if attempt < 20, dir != 0 {
                self.step(dir, attempt: attempt + 1)     // unreadable file → skip to the next one
            }
        }

        switch item {
        case .file(let path):
            DispatchQueue.global(qos: .userInitiated).async {
                let info = fileInfo(path)
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    let (frame, target) = self.layout(for: info.aspect, reshape: reshape)
                    DispatchQueue.global(qos: .userInitiated).async {
                        let img = autoreleasepool { loadFile(path, target: target, fill: fill) }
                        DispatchQueue.main.async { deliver(img, frame, info) }
                    }
                }
            }
        case .asset(let asset):
            let info = assetInfo(asset)
            let ar = info.aspect
            let (frame, target0) = layout(for: ar, reshape: reshape)
            let target = CGSize(width: target0.width * 1.08, height: target0.height * 1.08)   // headroom for the drift
            var box = target
            if fill, let ar, ar > 0 {                // a box with the photo's own shape that covers the frame
                box = CGSize(width: max(target.width, target.height * ar), height: max(target.height, target.width / ar))
            }
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat
            o.resizeMode = .exact                    // never hand back a full-resolution image
            o.isNetworkAccessAllowed = true          // fetch from iCloud Photos if not stored locally
            photoRequest = PHImageManager.default().requestImage(for: asset, targetSize: box,
                                                                contentMode: .aspectFit, options: o) { image, info2 in
                if (info2?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                if (info2?[PHImageCancelledKey] as? Bool) == true { return }
                let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                DispatchQueue.main.async { deliver(cg, frame, info) }
            }
        }
    }

    /// true while the timer only looks for new photos (nothing to cycle through yet)
    var timerIsRescan = false

    func restartTimer() {
        timer?.invalidate()
        timer = nil
        timerIsRescan = false
        if playlist.count <= 1 {
            // nothing to cycle: look for newly added photos once a minute instead
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refreshSource() }
            t.tolerance = 15
            RunLoop.main.add(t, forMode: .common)
            timer = t
            timerIsRescan = true
            return
        }
        guard !paused else { return }
        let t = Timer(timeInterval: Settings.interval, repeats: true) { [weak self] _ in
            guard let self, self.isVisibleNow, !self.menuOpen, !self.resizing else { return }
            if Date().timeIntervalSince(self.lastRefresh) > 6 * 3600 { self.refreshSource() }
            self.step(1)
        }
        t.tolerance = min(Settings.interval * 0.1, 30)   // lets macOS batch wake-ups → less CPU/energy
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func setFolders(_ urls: [URL]) {
        var dirs: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir)
            dirs.append(isDir.boolValue ? u : u.deletingLastPathComponent())
        }
        Settings.folders = Array(Set(dirs))
        Settings.source = "folders"
        reload()
    }

    // MARK: Caption & favorites

    private let monthYear: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return f
    }()

    /// "Lisbon · June 2023" (or "3 years ago" in On This Day). The place is looked up only while hovering.
    func updateCaption(lookUpPlace: Bool) {
        guard let info = shownInfo else { frameView.setCaption(nil, nil); return }
        var when: String?
        if let d = info.date {
            let years = Calendar.current.dateComponents([.year], from: d, to: Date()).year ?? 0
            if Settings.source == "photos:onthisday", years >= 1 {
                when = years == 1 ? "1 year ago" : "\(years) years ago"
            } else {
                when = monthYear.string(from: d)
            }
        }
        var place: String?
        if let c = info.coordinate {
            let key = String(format: "%.2f,%.2f", c.latitude, c.longitude)
            if let cached = placeCache[key] {
                place = cached.isEmpty ? nil : cached
            } else if lookUpPlace, !geocoding {
                geocoding = true
                AppDelegate.placeName(for: CLLocation(latitude: c.latitude, longitude: c.longitude)) { [weak self] name in
                    guard let self else { return }
                    self.geocoding = false
                    if let name { self.placeCache[key] = name }   // nil = lookup failed (offline…): try again next hover
                    // the photo may have changed meanwhile — look up whatever is on screen now
                    self.updateCaption(lookUpPlace: self.frameView.hovering && name != nil)
                }
            }
        }
        if place == nil && when == nil {
            frameView.setCaption(info.name, nil)
        } else {
            frameView.setCaption(place ?? when, place == nil ? nil : when)   // place on top, date below
        }
    }

    /// City (or region / country) for a location; "" when there's no name, nil when the lookup failed. Main thread.
    static func placeName(for loc: CLLocation, done: @escaping (String?) -> Void) {
        if #available(macOS 26, *) {
            guard let req = MKReverseGeocodingRequest(location: loc) else { done(nil); return }
            req.getMapItems { items, error in
                let r = items?.first?.addressRepresentations
                let name = r?.cityName ?? r?.regionName
                DispatchQueue.main.async { done(error != nil && items == nil ? nil : (name ?? "")) }
            }
        } else {
            legacyPlaceName(for: loc, done: done)
        }
    }

    @available(macOS, deprecated: 26)
    private static func legacyPlaceName(for loc: CLLocation, done: @escaping (String?) -> Void) {
        CLGeocoder().reverseGeocodeLocation(loc) { marks, error in
            let pm = marks?.first
            let name = pm?.locality ?? pm?.administrativeArea ?? pm?.country
            DispatchQueue.main.async { done(error != nil && marks == nil ? nil : (name ?? "")) }
        }
    }

    @objc func toggleFavorite() {
        guard let item = shownItem, var info = shownInfo else { return }
        let newValue = !info.isFavorite
        switch item {
        case .asset(let a):
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest(for: a).isFavorite = newValue
            }) { [weak self] ok, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ok {
                        info.isFavorite = newValue
                        self.markFavorite(newValue, for: item, info: info)
                    } else {
                        self.showError("Couldn't update Favorites in Photos", error)
                    }
                }
            }
        case .file(let path):
            let url = NSURL(fileURLWithPath: path)
            var tags = ((try? url.resourceValues(forKeys: [.tagNamesKey]))?[.tagNamesKey] as? [String]) ?? []
            if newValue { if !tags.contains("Favorite") { tags.append("Favorite") } } else { tags.removeAll { $0 == "Favorite" } }
            do {
                try url.setResourceValue(tags, forKey: .tagNamesKey)
                info.isFavorite = newValue
                markFavorite(newValue, for: item, info: info)
            } catch {
                showError("Couldn't tag the photo in Finder", error)
            }
        }
    }

    private func markFavorite(_ on: Bool, for item: Item, info: PhotoInfo) {
        // ignore if the slideshow already moved on to another photo
        if case .asset(let a)? = shownItem, case .asset(let b) = item, a.localIdentifier != b.localIdentifier { return }
        if case .file(let a)? = shownItem, case .file(let b) = item, a != b { return }
        shownInfo = info
        frameView.setFavorite(on)
        if let l = frameView.overlay.heart.layer {   // a little "pop" on the heart
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [1, 1.35, 0.92, 1]
            pop.keyTimes = [0, 0.35, 0.7, 1]
            pop.duration = 0.4
            l.add(pop, forKey: "pop")
        }
    }

    private func showError(_ title: String, _ error: Error?) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error?.localizedDescription ?? ""
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    // MARK: Menu

    // MARK: Delete (always confirmed, always recoverable)

    @objc func confirmDelete() {
        guard let item = shownItem else { return }          // pin the exact photo that's on screen right now
        let thumb = frameView.currentImage
        if loading {                                        // drop the photo still loading, so nothing changes behind the question
            generation += 1
            cancelPhotoRequest()
            loading = false
            if loadingDir > 0 { _ = playlist.prev() }      // ...and put it back in line, so it isn't skipped
            if loadingDir < 0 { _ = playlist.next() }      // (a redisplay didn't move the playlist at all)
        }

        // freeze the slideshow while the question is open
        let wasPaused = paused
        if !paused { paused = true; restartTimer() }

        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Delete this photo?"
        switch item {
        case .asset:
            a.informativeText = "It will move to Recently Deleted in Photos, where you can still recover it for 30 days."
        case .file(let p):
            a.informativeText = "“\((p as NSString).lastPathComponent)” will be moved to the Trash."
        }
        if let thumb {
            let w = CGFloat(thumb.width), h = CGFloat(thumb.height), side: CGFloat = 64
            let k = side / max(w, h)
            a.icon = NSImage(cgImage: thumb, size: NSSize(width: w * k, height: h * k))
        }
        let cancel = a.addButton(withTitle: "Cancel")       // default button: Return = Cancel
        cancel.keyEquivalent = "\r"
        let deleteButton = a.addButton(withTitle: "Delete")
        deleteButton.hasDestructiveAction = true
        deleteButton.keyEquivalent = ""                             // no key can trigger Delete — only a click
        NSApp.activate(ignoringOtherApps: true)
        let answer = a.runModal()

        let resume = { [weak self] in
            guard let self, !wasPaused else { return }
            self.paused = false
            self.restartTimer()
        }
        guard answer == .alertSecondButtonReturn else { resume(); return }
        moveToTrash(item, then: resume)                     // the slideshow waits until the delete is done
    }

    private func moveToTrash(_ item: Item, then done: @escaping () -> Void = {}) {
        switch item {
        case .asset(let asset):
            deletingID = asset.localIdentifier
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.deleteAssets([asset] as NSArray)
            }) { [weak self] ok, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.deletingID = nil
                    if ok { self.afterDelete(item) }
                    else if let e = error as NSError?, e.code != 3072 /* user cancelled macOS's own prompt */ {
                        self.showError("Couldn't delete the photo", e)
                    }
                    done()
                }
            }
        case .file(let path):
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)   // Trash, never permanent
                afterDelete(item)
            } catch {
                showError("Couldn't move the photo to the Trash", error)
            }
            done()
        }
    }

    /// The deleted photo leaves the frame — unless the frame already moved on, then nothing is skipped.
    private func afterDelete(_ deleted: Item) {
        if isShown(deleted) {
            shownItem = nil
            shownInfo = nil
            step(1)
        }
        refreshSource()
    }

    private func isShown(_ item: Item) -> Bool {
        switch (shownItem, item) {
        case (.asset(let a)?, .asset(let b)): return a.localIdentifier == b.localIdentifier
        case (.file(let a)?, .file(let b)): return a == b
        default: return false
        }
    }

    // MARK: Menu

    static let intervals: [(String, String, Double)] = [
        ("10 seconds", "10 sec", 10), ("30 seconds", "30 sec", 30), ("1 minute", "1 min", 60), ("5 minutes", "5 min", 300),
        ("15 minutes", "15 min", 900), ("30 minutes", "30 min", 1800), ("1 hour", "1 hour", 3600), ("1 day", "1 day", 86400)]
    static let sizes: [(String, Int)] = [("Small", 70), ("Medium", 120), ("Large", 220), ("Extra Large", 380)]
    static let dimModes = ["Off", "Evenings", "With Dark Mode"]

    func sourceName(short: Bool) -> String {
        let src = Settings.source
        switch src {
        case "photos": return short ? "Library" : "Photos library"
        case "photos:favorites": return short ? "Favorites" : "Photos favorites"
        case "photos:onthisday": return "On This Day"
        case _ where src.hasPrefix("photos:album:"):
            let id = String(src.dropFirst("photos:album:".count))
            return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject?.localizedTitle ?? "Album"
        default: return "Folders"
        }
    }

    var sizeName: String {
        let cur = Int((baseArea / 1000).rounded())
        return AppDelegate.sizes.first { abs(cur - $0.1) <= $0.1 / 8 }?.0 ?? "Custom"
    }

    private func switchRow(_ title: String, on: Bool, checkColumn: Bool = false, to m: NSMenu, _ change: @escaping (Bool) -> Void) {
        let i = NSMenuItem()
        i.view = SwitchRow(title, on: on, inset: checkColumn ? MenuMetrics.checkInset : MenuMetrics.textInset, onChange: change)
        m.addItem(i)
    }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    @discardableResult
    private func item(_ title: String, _ icon: String?, _ sel: Selector?, on: Bool = false, badge: String? = nil,
                      tag: Int = 0, value: Any? = nil, key: String = "", to m: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        i.state = on ? .on : .off
        i.tag = tag
        i.representedObject = value
        if let icon { i.image = symbol(icon) }
        if let badge { i.badge = NSMenuItemBadge(string: badge) }
        m.addItem(i)
        return i
    }

    private func submenu(_ title: String, _ icon: String, badge: String? = nil, in m: NSMenu, build: (NSMenu) -> Void) {
        let i = item(title, icon, nil, badge: badge, to: m)
        let sub = NSMenu()
        build(sub)
        i.submenu = sub
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        frameView.syncHover()
        // if a change was due while the menu was open, catch up a moment after it closes
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refreshIfStale() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // slim header: what's playing
        let header = MenuHeaderView()
        let n = playlist.count
        header.subtitle.stringValue = n == 0 ? "No photos yet" : "\(n.formatted()) photos · \(sourceName(short: false))"
        let headerItem = NSMenuItem()
        headerItem.view = header
        menu.addItem(headerItem)
        menu.addItem(.separator())

        // Photos
        menu.addItem(.sectionHeader(title: "Photos"))
        submenu("Photo Source", "photo.on.rectangle.angled", badge: sourceName(short: true), in: menu) { m in
            item("Folders on this Mac", "folder", #selector(selectSource(_:)), on: Settings.source == "folders", value: "folders", to: m)
            item("Choose Folders…", "folder.badge.plus", #selector(chooseFolders), to: m)
            m.addItem(.separator())
            m.addItem(.sectionHeader(title: "Photos App"))
            item("Whole Library", "photo.stack", #selector(selectSource(_:)), on: Settings.source == "photos", value: "photos", to: m)
            item("Favorites", "heart", #selector(selectSource(_:)), on: Settings.source == "photos:favorites", value: "photos:favorites", to: m)
            item("On This Day", "calendar", #selector(selectSource(_:)), on: Settings.source == "photos:onthisday", value: "photos:onthisday", to: m)
            let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if st == .authorized || st == .limited {
                let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
                if albums.count > 0 {
                    submenu("Albums", "rectangle.stack", in: m) { am in
                        albums.enumerateObjects { c, _, _ in
                            guard let t = c.localizedTitle else { return }
                            let v = "photos:album:" + c.localIdentifier
                            self.item(t, nil, #selector(self.selectSource(_:)), on: Settings.source == v, value: v, to: am)
                        }
                    }
                }
            }
        }
        switch shownItem {
        case .file?: item("Show in Finder", "magnifyingglass", #selector(reveal), to: menu)
        case .asset?: item("Show in Photos", "photo", #selector(showInPhotos), to: menu)
        case nil: break
        }
        if shownItem != nil { item("Delete Photo…", "trash", #selector(confirmDelete), to: menu) }

        // Slideshow
        menu.addItem(.sectionHeader(title: "Slideshow"))
        let iv = AppDelegate.intervals.first { $0.2 == Settings.interval }?.1 ?? "\(Int(Settings.interval)) sec"
        submenu("Change Every", "timer", badge: iv, in: menu) { m in
            for (title, _, secs) in AppDelegate.intervals {
                item(title, nil, #selector(setInterval(_:)), on: Settings.interval == secs, tag: Int(secs), to: m)
            }
        }
        switchRow("Shuffle", on: Settings.shuffle, to: menu) { [weak self] _ in self?.toggleShuffle() }

        // Appearance
        menu.addItem(.sectionHeader(title: "Appearance"))
        submenu("Frame Style", "photo.artframe", badge: FrameView.styles[Settings.style].name, in: menu) { m in
            for (n, s) in FrameView.styles.enumerated() {
                item(s.name, nil, #selector(setStyle(_:)), on: Settings.style == n, tag: n, to: m)
            }
            m.addItem(.separator())
            item("Fill Frame", "rectangle.fill", #selector(setFill(_:)), on: Settings.fill, tag: 1, to: m)
            item("Show Whole Photo", "rectangle.center.inset.filled", #selector(setFill(_:)), on: !Settings.fill, tag: 0, to: m)
            m.addItem(.separator())
            switchRow("Slow Drift", on: Settings.drift, checkColumn: true, to: m) { [weak self] _ in self?.toggleDrift() }
            switchRow("Details on Hover", on: Settings.hoverDetails, checkColumn: true, to: m) { [weak self] _ in self?.toggleHoverDetails() }
        }
        submenu("Frame Size", "arrow.up.left.and.arrow.down.right", badge: sizeName, in: menu) { m in
            for (title, area) in AppDelegate.sizes {
                item(title, nil, #selector(setSize(_:)), on: sizeName == title, tag: area, to: m)
            }
            m.addItem(.separator())
            switchRow("Adapt to Each Photo", on: Settings.adapt, checkColumn: true, to: m) { [weak self] _ in self?.toggleAdapt() }
        }
        submenu("Dim at Night", "moon.stars", badge: AppDelegate.dimModes[Settings.dimMode], in: menu) { m in
            for (n, title) in ["Off", "Evenings (8 pm – 7 am)", "With Dark Mode"].enumerated() {
                item(title, nil, #selector(setDimMode(_:)), on: Settings.dimMode == n, tag: n, to: m)
            }
        }

        menu.addItem(.separator())
        submenu("Settings", "gearshape", in: menu) { m in
            switchRow("Keep Above Other Windows", on: Settings.onTop, to: m) { [weak self] _ in self?.toggleOnTop() }
            switchRow("Hide from Screen Sharing", on: Settings.hideFromSharing, to: m) { [weak self] _ in self?.toggleHideFromSharing() }
            switchRow("Show Menu Bar Icon", on: Settings.menuIcon, to: m) { [weak self] _ in self?.toggleMenuIcon() }
            switchRow("Open at Login", on: SMAppService.mainApp.status == .enabled, to: m) { [weak self] _ in self?.toggleLogin() }
            m.addItem(.separator())
            item("Reset Position", "arrow.down.right.square", #selector(resetPosition), to: m)
        }
        item("Quit Photo Frame", "xmark.circle", #selector(quit), key: "q", to: menu)
    }

    @objc func nextPhoto() { step(1) }
    @objc func prevPhoto() { step(-1) }
    @objc func pauseAction() { togglePause() }
    func togglePause() { paused.toggle(); frameView.setPaused(paused); restartTimer() }
    @objc func resetPosition() { placeDefault(); saveFrameNow() }
    /// Keep this photo on the frame while you look at it elsewhere (Play on the frame resumes).
    func holdForLookup() {
        if !paused { togglePause() }
    }

    /// Opens Photos right at the photo on the frame, so you can see it among the shots around it.
    @objc func showInPhotos() {
        guard case .asset(let asset)? = shownItem else { return }
        holdForLookup()
        let id = asset.localIdentifier.replacingOccurrences(of: "\"", with: "")
        let script = """
        tell application "Photos"
            activate
            spotlight media item id "\(id)"
        end tell
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let err = Pipe()
        p.standardError = err
        p.terminationHandler = { [weak self] proc in
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            guard proc.terminationStatus != 0 else { return }
            DispatchQueue.main.async { self?.showInPhotosFailed(msg) }
        }
        do { try p.run() } catch { showInPhotosFailed(error.localizedDescription) }
    }

    private func showInPhotosFailed(_ msg: String) {
        if msg.contains("-1743") {   // the user said no to "Photo Frame wants to control Photos"
            let a = NSAlert()
            a.messageText = "Photo Frame needs permission to open Photos"
            a.informativeText = "Allow Photo Frame under Automation → Photos in System Settings, then try again."
            a.addButton(withTitle: "Open System Settings")
            a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn,
               let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(u)
            }
        } else {
            // couldn't jump to the exact photo (e.g. it lives in a shared album): at least open Photos
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app"))
        }
    }

    // MARK: Changes made in Photos itself

    private var libraryChangeWork: DispatchWorkItem?
    /// The photo this app is deleting right now (its own completion handler moves on, not the observer).
    var deletingID: String?

    /// Deleted or favorited the photo in Photos? The frame follows along.
    /// Only real changes count: iCloud's constant background syncing doesn't reshuffle anything.
    func photoLibraryDidChange(_ change: PHChange) {
        DispatchQueue.main.async { [weak self] in
            guard let self, Settings.source.hasPrefix("photos") else { return }
            if case .asset(let a)? = self.shownItem, let d = change.changeDetails(for: a) {
                if d.objectWasDeleted {
                    if a.localIdentifier != self.deletingID { self.afterDelete(.asset(a)) }   // deleted in Photos: move on
                    return
                }
                if let after = d.objectAfterChanges, var info = self.shownInfo, info.isFavorite != after.isFavorite {
                    info.isFavorite = after.isFavorite
                    self.shownInfo = info
                    self.frameView.setFavorite(after.isFavorite)
                }
            }
            guard self.playlist.membershipChanged(in: change) else { return }
            self.libraryChangeWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.refreshSource() }
            self.libraryChangeWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)   // let bursts settle
        }
    }

    @objc func reveal() {
        if case .file(let p)? = shownItem {
            holdForLookup()
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
        }
    }
    @objc func selectSource(_ s: NSMenuItem) {
        guard let v = s.representedObject as? String else { return }
        if v == "folders", Settings.folders.isEmpty { chooseFolders(); return }
        Settings.source = v
        reload()
    }
    @objc func chooseFolders() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.treatsFilePackagesAsDirectories = true
        p.prompt = "Use Folders"
        p.message = "Choose one or more folders with the photos to display."
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK { setFolders(p.urls) }
    }
    @objc func setInterval(_ s: NSMenuItem) { Settings.interval = Double(s.tag); restartTimer() }
    @objc func toggleShuffle() { Settings.shuffle.toggle(); playlist.reshuffle(); step(1) }
    @objc func setStyle(_ s: NSMenuItem) { Settings.style = s.tag; applyAppearance(); step(0, reshape: true) }
    @objc func toggleAdapt() { Settings.adapt.toggle(); applyFrame(panel.frame); step(0, reshape: true) }
    @objc func setSize(_ s: NSMenuItem) {
        baseArea = CGFloat(s.tag) * 1000
        Settings.baseArea = Double(baseArea)
        step(0, reshape: true)
    }
    @objc func setFill(_ s: NSMenuItem) {
        Settings.fill = s.tag == 1
        if !Settings.fill { frameView.stopDrift() }   // the whole photo stays whole: no zoom
        applyAppearance()
        step(0)
    }
    @objc func toggleDrift() {
        Settings.drift.toggle()
        if !Settings.drift { frameView.stopDrift() }   // turning on starts with the next photo
    }
    @objc func toggleHoverDetails() { Settings.hoverDetails.toggle(); applyAppearance() }
    @objc func setDimMode(_ s: NSMenuItem) { Settings.dimMode = s.tag; updateDim(animated: true) }
    @objc func toggleOnTop() { Settings.onTop.toggle(); applyAppearance() }
    @objc func toggleHideFromSharing() { Settings.hideFromSharing.toggle(); applyAppearance() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            showError("Couldn't change login item", error)
        }
    }
    @objc func toggleMenuIcon() { Settings.menuIcon.toggle(); updateStatusItem() }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
