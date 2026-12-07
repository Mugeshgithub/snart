// Copyright 2026 CognivexAI. Apache License 2.0.
import AppKit

/// The live bubble's three sizes: a compact card (the newest line, still readable), today's
/// bubble, and a tall transcript. The app now shows only the resizable Normal one (Mini and Large
/// remain for the debug commands and earlier saved frames).
enum BubbleSize: String, CaseIterable {
    case mini, normal, large

    /// Mini → Normal → Large → Mini (debug `bubbleSize`).
    var next: BubbleSize {
        switch self {
        case .mini: .normal
        case .normal: .large
        case .large: .mini
        }
    }

    /// The header's two controls, one step at a time.
    var smaller: BubbleSize? { self == .large ? .normal : self == .normal ? .mini : nil }
    var larger: BubbleSize? { self == .mini ? .normal : self == .normal ? .large : nil }

    /// A double-click on the header: Normal ⇄ Large (Mini opens to Normal).
    var toggled: BubbleSize { self == .normal ? .large : .normal }

    /// Room for the pair, the controls and the last two messages, up to two lines each.
    static let miniSize = NSSize(width: 340, height: 132)
    static let normalSize = NSSize(width: 340, height: 214)
    static let largeSize = NSSize(width: 480, height: 600)

    /// How small and large the window may be dragged in this size.
    func limits(screen: NSRect) -> (min: NSSize, max: NSSize) {
        switch self {
        case .mini: return (Self.miniSize, Self.miniSize)
        // The bubble people use: any size they drag it to, from two messages and the talk controls
        // up to half the screen wide and its full height.
        case .normal: return (NSSize(width: 300, height: 200), NSSize(width: max(420, screen.width / 2), height: max(440, screen.height)))
        case .large:
            // A real reading space at least (clearly bigger than Normal), about half the screen at most.
            let maxSize = NSSize(width: max(420, screen.width / 2), height: max(440, screen.height))
            return (NSSize(width: 420, height: 440), maxSize)
        }
    }
}

/// Where the bubble is in each size, kept across launches: the size chosen, Normal's frame and
/// Large's frame (Mini sits at the top of whichever it came from).
struct BubbleFrames: Equatable {
    var size: BubbleSize = .normal
    var normal: NSRect?
    var large: NSRect?

    private static let sizeKey = "bubbleSize", normalKey = "bubbleNormalFrame", largeKey = "bubbleLargeFrame"

    static func load(_ d: UserDefaults = .standard) -> BubbleFrames {
        func rect(_ k: String) -> NSRect? {
            guard let s = d.string(forKey: k) else { return nil }
            let r = NSRectFromString(s)
            return r.width > 0 && r.height > 0 ? r : nil
        }
        // One bubble, sized by dragging: Mini and Large have no buttons any more, so a bubble left in
        // either opens as the resizable one.
        return BubbleFrames(size: .normal, normal: rect(normalKey), large: rect(largeKey))
    }

    func save(_ d: UserDefaults = .standard) {
        d.set(size.rawValue, forKey: Self.sizeKey)
        if let normal { d.set(NSStringFromRect(normal), forKey: Self.normalKey) }
        if let large { d.set(NSStringFromRect(large), forKey: Self.largeKey) }
    }

    /// The window moved or was resized: remembered for the size it is in.
    mutating func record(_ frame: NSRect) {
        switch size {
        case .normal: normal = frame
        case .large: large = frame
        case .mini: break
        }
    }

    /// The frame for `size`, switching from `current`: the size it had before (else its default),
    /// grown or shrunk from where the bubble is now, never moved somewhere it was earlier. The top
    /// edge stays put, and so does the side nearer the screen's edge (right edge on the right half,
    /// left edge on the left), so switching sizes never makes the bubble jump. Then held within the
    /// screen and the size's limits.
    func frame(for size: BubbleSize, from current: NSRect, screen: NSRect) -> NSRect {
        let saved: NSRect? = size == .normal ? normal : size == .large ? large : nil
        let def = size == .mini ? BubbleSize.miniSize : size == .normal ? BubbleSize.normalSize : BubbleSize.largeSize
        let (lo, hi) = size.limits(screen: screen)
        let w = min(max(saved?.width ?? def.width, lo.width), hi.width)
        let h = min(max(saved?.height ?? def.height, lo.height), hi.height)
        let x = current.midX >= screen.midX ? current.maxX - w : current.minX
        var r = NSRect(x: x, y: current.maxY - h, width: w, height: h)
        r.origin.x = min(max(r.minX, screen.minX), screen.maxX - r.width)
        r.origin.y = min(max(r.minY, screen.minY), screen.maxY - r.height)
        return r
    }
}

/// The Large transcript follows the newest line unless the user scrolled up to read; then a
/// "Jump to latest" chip shows. The end of the list going out of sight right after a new line
/// came is that line pushing it, not the user: ignored for `settle` seconds.
struct TranscriptFollow: Equatable {
    static let settle = 0.6

    private(set) var following = true
    private(set) var lastAuto = Date.distantPast

    var showsJump: Bool { !following }

    /// A new line came: whether to scroll to it.
    mutating func newLine(now: Date = Date()) -> Bool {
        guard following else { return false }
        lastAuto = now
        return true
    }

    /// The end of the list came into sight, or went out of it.
    mutating func endVisible(_ visible: Bool, now: Date = Date()) {
        if visible { following = true } else if now.timeIntervalSince(lastAuto) > Self.settle { following = false }
    }

    /// "Jump to latest".
    mutating func jump(now: Date = Date()) {
        following = true
        lastAuto = now
    }
}
