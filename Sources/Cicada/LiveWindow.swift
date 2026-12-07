// Copyright 2026 CognivexAI. Apache License 2.0.
import AppKit
import SwiftUI

/// Snart's one window, a small floating glass drop: the language pair, the latest exchange (scroll
/// up for the rest), and what happens when you talk. Floats over the meeting app without taking
/// focus, stays out of screen sharing, remembers where it was put. Settings open from the gear.
@MainActor
final class LiveWindowController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var model: AppModel?
    /// Where earlier builds kept the bubble's frame: taken over once as Normal's.
    private static let autosave = "SnartDrop"
    static let size = BubbleSize.normalSize
    /// The size chosen and each size's frame, kept across launches (`BubbleSize.swift`).
    private var frames = BubbleFrames.load()

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        guard let model else { return }
        if panel == nil {
            let p = LivePanel(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.borderless, .nonactivatingPanel, .resizable],
                              backing: .buffered, defer: false)
            // The drop draws its own glass and corners: the window itself is clear.
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.isReleasedWhenClosed = false
            // Others never see it when you share your screen.
            p.sharingType = .none
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.delegate = self
            let host = FirstClickHostingView(rootView: LiveView(model: model, store: model.store, settings: model.settings, notes: model.notes,
                                                                close: { [weak self] in self?.hide() }))
            host.wantsLayer = true
            host.layer?.backgroundColor = .clear
            // The window's size is the bubble's to set (Mini is shorter than the full layout): SwiftUI's frames don't limit it.
            host.sizingOptions = []
            p.contentView = host
            if p.setFrameUsingName(Self.autosave) {
                if frames.normal == nil { frames.normal = p.frame }
            } else if let screen = NSScreen.main?.visibleFrame {
                p.setFrame(NSRect(x: screen.maxX - Self.size.width - 16, y: screen.maxY - Self.size.height - 12,
                                  width: Self.size.width, height: Self.size.height), display: false)
            }
            panel = p
            apply(frames.size, animate: false)
        }
        panel?.orderFrontRegardless()
    }

    var size: BubbleSize { frames.size }

    /// Mini, Normal or Large: that size's last width and height (or its default), grown from where
    /// the bubble is now (`BubbleFrames.frame`), and that size's limits. Out of screen capture in every size: the same panel.
    func setSize(_ size: BubbleSize) {
        guard panel != nil else { frames.size = size; frames.save(); model?.bubbleSize = size; return }
        apply(size, animate: true)
    }

    /// ⌃⌥M.
    func cycleSize() { setSize(frames.size.next) }

    private func apply(_ size: BubbleSize, animate: Bool) {
        guard let p = panel else { return }
        let screen = (p.screen ?? NSScreen.main)?.visibleFrame ?? p.frame
        let target = frames.frame(for: size, from: p.frame, screen: screen)
        frames.size = size
        // The view switches first, so the full bubble's layout never holds the window at its height.
        if model?.bubbleSize != size { model?.bubbleSize = size }
        let (lo, hi) = size.limits(screen: screen)
        p.minSize = NSSize(width: min(lo.width, p.frame.width), height: min(lo.height, p.frame.height))
        p.maxSize = NSSize(width: max(hi.width, p.frame.width), height: max(hi.height, p.frame.height))
        p.setFrame(target, display: true, animate: animate && p.isVisible)
        p.minSize = lo
        p.maxSize = hi
        frames.record(p.frame)
        frames.save()
        if model?.bubbleSize != size { model?.bubbleSize = size }
    }

    /// Dragging an edge stays within the size's limits. The panel's own min and max don't hold:
    /// the hosting view resets them, which let the bubble be dragged down to a dot.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let screen = (sender.screen ?? NSScreen.main)?.visibleFrame ?? sender.frame
        let (lo, hi) = frames.size.limits(screen: screen)
        return NSSize(width: min(max(frameSize.width, lo.width), hi.width),
                      height: min(max(frameSize.height, lo.height), hi.height))
    }

    func windowDidMove(_ notification: Notification) { remember() }
    func windowDidResize(_ notification: Notification) { remember() }

    private func remember() {
        guard let p = panel else { return }
        frames.record(p.frame)
        frames.save()
    }

    func hide() { panel?.orderOut(nil) }
    /// Keys for the bubble's text field, without bringing the app forward (the call stays in front).
    func takeKeys() { panel?.makeKey() }

    /// Debug (`liveCapturable`): let `screencapture -l` see it, to check the glass as drawn.
    func setCapturable(_ on: Bool) { panel?.sharingType = on ? .readOnly : .none }
    var windowNumber: Int? { panel?.windowNumber }
}

private final class LivePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// What is being heard right now, before the line is finished.
struct LiveDraft: Equatable {
    var src = ""
    var dst = ""
}

/// The water drop: frosted glass, a sheen from the top-left like light on water, a faint blue
/// depth at the bottom (the brand's ring colour), and a hairline rim. No heavy outline.
struct DropBackground: View {
    var radius: CGFloat = 26
    private static let blue = Color(red: 0.23, green: 0.51, blue: 0.96)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.2)],
                                      startPoint: .top, endPoint: .bottom))
            shape.fill(RadialGradient(colors: [Self.blue.opacity(0.10), .clear], center: .bottom, startRadius: 0, endRadius: 220))
            // The highlight a drop of water catches.
            Ellipse().fill(Color.white.opacity(0.6)).frame(width: 130, height: 34).blur(radius: 14)
                .offset(x: -8, y: -6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipShape(shape)
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.9), Color.white.opacity(0.25), Self.blue.opacity(0.18)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
        }
    }
}

/// A small glass capsule for chips and the talk line.
private struct Bead: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Capsule().fill(Color.white.opacity(0.55)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 0.6))
    }
}

struct LiveView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var notes: NotesEngine
    @ObservedObject var account = SnartAccount.shared
    var close: () -> Void = {}
    /// Debug renders only (`bubbleRender`): lines shown as a running meeting's, nothing heard.
    var preview: [TranscriptLine]? = nil
    /// The drop shows the conversation or the meeting's notes.
    @State private var showNotes = false
    @State private var dontAskStart = false
    /// Large: following the newest line, or reading back (`TranscriptFollow`).
    @State private var follow = TranscriptFollow()
    /// The talk line as a text field: what you type goes out in their language, in your voice.
    @State private var typing = false
    @State private var typed = ""
    @FocusState private var typingFocused: Bool

    private var size: BubbleSize { model.bubbleSize }
    private func setSize(_ s: BubbleSize) { model.liveWindow.setSize(s) }

    private var session: Session? {
        if let preview = preview ?? model.bubblePreview { return Session(id: "preview", title: "", startedAt: Date().addingTimeInterval(-754), endedAt: nil, lines: preview, hasAudio: false) }
        return store.session(store.liveID ?? model.lastCallID)
    }
    private var running: Bool { preview != nil || model.bubblePreview != nil || model.running }
    /// A call open (running or paused): typed lines can join it.
    private var callOpen: Bool { running || model.paused }
    /// The transcript stays in sight when paused and after End call, until the next Start.
    private var showsTranscript: Bool { callOpen || !(session?.lines.isEmpty ?? true) }

    var body: some View {
        if size == .mini { mini } else { full }
    }

    private var full: some View {
        VStack(spacing: 8) {
            header
            if settings.speakEnabled, let strip = micStrip { strip }
            if let at = model.misheardAt, Date().timeIntervalSince(at) < 20 { misheardStrip }
            if let notice = model.accountNotice { accountStrip(notice) }
            if showNotes { notesView } else if showsTranscript && !model.startAsked { transcript } else { idle }
            footer
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
        .background(DropBackground())
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark(size: 16)
            direction
            Spacer(minLength: 4)
            // Under 10 minutes left on the account, the time left takes the clock's place.
            let low = MinutesLeftPill.shows(signedIn: account.signedIn, secondsLeft: account.secondsLeft)
            if running {
                // At the narrowest bubble, LIVE and the clock don't both fit: the clock goes first.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { indicator; timeLeftOrClock(low) }
                    indicator
                }
            } else if low {
                MinutesLeftPill(account: account)
            }
            // Tight: six icons fit beside the pair at the narrowest bubble (300 pt); the clock gives way.
            HStack(spacing: 0) {
                // Their side read aloud to you, in your language, with the Mac's voice.
                iconButton(settings.readAloud ? "speaker.wave.2.fill" : "speaker.slash",
                           help: settings.readAloud ? "Reading them aloud to you. Click to stop" : "Read them aloud to you (headphones are best)",
                           tint: settings.readAloud ? Palette.accent : nil) {
                    settings.readAloud.toggle()
                    if !settings.readAloud { model.readAloud.stop() }
                }
                iconButton(showNotes ? "bubble.left.and.text.bubble.right" : "list.bullet.rectangle",
                           help: showNotes ? "Back to the conversation" : "Meeting notes") {
                    withAnimation(.easeOut(duration: 0.15)) { showNotes.toggle() }
                }
                // Smaller and larger, one step each: Mini ⇄ Normal ⇄ Large (⌃⌥M cycles them too).
                iconButton("minus", help: "Smaller (⌃⌥M cycles the sizes)", enabled: size.smaller != nil) {
                    if let s = size.smaller { setSize(s) }
                }
                iconButton("plus", help: "Larger: the whole meeting (⌃⌥M cycles the sizes)", enabled: size.larger != nil) {
                    if let s = size.larger { setSize(s) }
                }
                iconButton("gearshape", help: "Settings") { model.openSettings(.ai) }
                iconButton("xmark", help: "Hide. Reopen it from the menu bar.") { close() }
            }
        }
        .frame(height: 22)
        // A double-click on the bar: Normal ⇄ Large. The buttons keep their own clicks.
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { setSize(size.toggled) }
    }

    @ViewBuilder private var indicator: some View {
        if model.liveOn {
            Text(verbatim: "LIVE").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.accent)
                .fixedSize()
                .help("Live mode: translating while people talk")
        } else {
            Circle().fill(Palette.accent).frame(width: 6, height: 6)
        }
    }

    @ViewBuilder private func timeLeftOrClock(_ low: Bool) -> some View {
        if low {
            MinutesLeftPill(account: account)
        } else if let start = session?.startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(verbatim: TranscriptExport.clock(max(0, ctx.date.timeIntervalSince(start))))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.secondary).fixedSize()
            }
        }
    }

    private func iconButton(_ name: String, help: String, enabled: Bool = true, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint ?? Palette.secondary)
                .frame(width: 19, height: 20).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(help)
    }

    // MARK: Mini

    /// Compact: the header's pair and size controls, then the newest translation on two readable
    /// lines. A click on the text opens Normal.
    private var mini: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                BrandMark(size: 14)
                if model.liveOn {
                    Text(verbatim: "LIVE").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.accent)
                } else if running {
                    Circle().fill(Palette.accent).frame(width: 6, height: 6)
                }
                direction
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    iconButton("plus", help: "Larger (⌃⌥M cycles the sizes)") { setSize(.normal) }
                    iconButton("xmark", help: "Hide. Reopen it from the menu bar.") { close() }
                }
            }
            .frame(height: 22)
            VStack(alignment: .leading, spacing: 5) {
                if miniMessages.isEmpty {
                    Text(verbatim: idleLine).font(.system(size: 13, design: .rounded)).foregroundStyle(Palette.tertiary)
                }
                ForEach(Array(miniMessages.enumerated()), id: \.offset) { _, m in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: m.label).font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(m.me ? Palette.accent : Palette.tertiary)
                            .frame(width: 24, alignment: .leading)
                        Text(verbatim: m.text).font(.system(size: 13, design: .rounded)).foregroundStyle(Palette.ink)
                            .lineLimit(2).truncationMode(.head)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { setSize(.normal) }
            .help("Click to open")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
        .background(DropBackground(radius: 22))
    }

    private var idleLine: String { running ? "Snart is listening" : model.paused ? "Paused" : "Ready when you are" }

    /// Mini's two newest messages: the call's last lines, then what is being heard, newest last.
    private var miniMessages: [(label: String, text: String, me: Bool)] {
        var out: [(label: String, text: String, me: Bool)] = (session?.lines.suffix(2) ?? []).map { line in
            let me = line.speaker == "me"
            let text = (line.dst?.isEmpty == false ? line.dst : nil) ?? line.src
            return (me ? "You" : line.srcLang.uppercased().prefix(2).description, text, me)
        }
        if model.liveOn, !model.liveCaption.dst.isEmpty { out.append((theirs, model.liveCaption.dst, false)) }
        else if !model.draft.dst.isEmpty { out.append((theirs, model.draft.dst, false)) }
        return Array(out.suffix(2))
    }

    private var mine: String { model.myCode.uppercased() }
    private var theirs: String { model.theirCode.uppercased() }
    private var myName: String { VoiceSettings.name(model.myCode) }
    private var theirName: String { VoiceSettings.name(model.theirCode) }

    /// The pair in one chip: yours on the left, theirs on the right, each a menu; the arrows swap them.
    private var direction: some View {
        HStack(spacing: 2) {
            languageMenu(mine, help: "You speak \(myName)") { model.setLanguages(mine: $0, theirs: model.theirCode) }
            Button { model.swapLanguages() } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.secondary)
                    .frame(width: 18, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Swap")
            languageMenu(theirs, help: "They speak \(theirName)") { model.setLanguages(mine: model.myCode, theirs: $0) }
        }
        .padding(.horizontal, 4).frame(height: 22)
        .modifier(Bead())
    }

    private func languageMenu(_ code: String, help: String, pick: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(sourceLanguages, id: \.code) { l in Button(l.name) { pick(l.code) } }
        } label: {
            Text(verbatim: code).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink)
                .padding(.horizontal, 4)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(help)
    }

    // MARK: Conversation

    @ViewBuilder
    private var idle: some View {
        if model.startAsked { startConfirm } else { readyView }
    }

    /// "Start the call?" before a Snart plan's minutes start counting (`AppModel.requestStart`).
    /// Not yet is the easy answer, as End call's Keep going is.
    private var startConfirm: some View {
        VStack(spacing: 8) {
            Text(verbatim: "Start the call?").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
            Text(verbatim: "Minutes count from Start until End call." + (account.minutesLeft.map { " \($0) min left." } ?? ""))
                .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { model.startAsked = false } label: {
                    Text(verbatim: "Not yet").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12).frame(height: 26).modifier(Bead()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Button { model.confirmStart(dontAskAgain: dontAskStart) } label: {
                    Text(verbatim: "Start").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 26)
                        .background(Capsule().fill(Palette.accent))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Toggle(isOn: $dontAskStart) {
                Text(verbatim: "Don't ask again").font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
            }
            .toggleStyle(.checkbox).controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var readyView: some View {
        VStack(spacing: 10) {
            Text(verbatim: "Ready when you are.")
                .font(.system(size: 12)).foregroundStyle(Palette.secondary)
            Button { model.setRunning(true) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").font(.system(size: 11, weight: .semibold))
                    Text(verbatim: "Start").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 30)
                .background(Capsule().fill(LinearGradient(colors: [Color(red: 0.23, green: 0.51, blue: 0.96),
                                                                   Color(red: 0.11, green: 0.31, blue: 0.85)],
                                                          startPoint: .top, endPoint: .bottom)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Sized to the latest exchange; earlier lines are above it, a scroll away, fading out at the top.
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    // Large holds the whole meeting; Normal the latest stretch.
                    let lines = size == .large ? (session?.lines ?? []) : Array((session?.lines ?? []).suffix(80))
                    if lines.isEmpty && model.draft.src.isEmpty {
                        Text(verbatim: model.paused ? "Paused" : "Snart is listening").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center).padding(.top, 18)
                    }
                    ForEach(lines) { line in row(line) }
                    // Live mode: their words as heard, and the translation phrase by phrase.
                    if model.liveOn {
                        if !model.liveCaption.src.isEmpty {
                            pair(label: theirs, src: model.liveCaption.src, dst: model.liveCaption.dst, me: false)
                        }
                    } else if !model.draft.src.isEmpty {
                        pair(label: theirs, src: model.draft.src, dst: model.draft.dst, me: false).opacity(0.55)
                    }
                    Color.clear.frame(height: 1).id("end")
                        .onAppear { follow.endVisible(true) }
                        .onDisappear { follow.endVisible(false) }
                }
                .padding(.horizontal, 2)
            }
            .overlay(alignment: .bottom) {
                if size == .large, follow.showsJump {
                    Button {
                        follow.jump()
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                    } label: {
                        Label("Jump to latest", systemImage: "arrow.down").font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Palette.ink).padding(.horizontal, 10).frame(height: 22).modifier(Bead())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 4)
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                         .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            // Large stays where the user scrolled to read; otherwise every new line comes into view.
            .onChange(of: session?.lines.count) { _, _ in
                guard size != .large || follow.newLine() else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: model.draft) { _, _ in if size != .large || follow.following { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: model.liveCaption) { _, _ in if size != .large || follow.following { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: size) { _, _ in follow.jump(); proxy.scrollTo("end", anchor: .bottom) }
        }
        .frame(maxHeight: .infinity)
    }

    private func row(_ line: TranscriptLine) -> some View {
        let me = line.speaker == "me"
        return pair(label: me ? "You" : line.srcLang.uppercased().prefix(2).description, src: line.src, dst: line.dst ?? "…", me: me)
    }

    /// The original small and grey, the translation larger: the line you read is the translation.
    private func pair(label: String, src: String, dst: String, me: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: label).font(.system(size: 9, weight: .bold))
                    .foregroundStyle(me ? Palette.accent : Palette.tertiary).frame(width: 24, alignment: .leading)
                Text(verbatim: src).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Text(verbatim: dst.isEmpty ? "…" : dst)
                .font(.system(size: 14, weight: me ? .regular : .medium, design: .rounded)).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .padding(.leading, 30)
        }
    }

    // MARK: Notes

    private var notesView: some View {
        let n = notes.notes
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                if n.isEmpty && n.todos.isEmpty && n.conclusions.isEmpty {
                    Text(verbatim: ling.usable ? "Notes appear here after a minute or so of talk."
                                               : "Notes need an AI key: add one in Settings.")
                        .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.top, 18)
                }
                if !n.summary.isEmpty {
                    Text(verbatim: n.summary).font(.system(size: 13, design: .rounded)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                noteList("Decisions", icon: "checkmark.seal", n.conclusions.map(\.text))
                noteList("To-dos", icon: "circle", n.todos.map { t in t.owner.map { "\(t.text) · \($0)" } ?? t.text })
                ForEach(n.topics) { topic in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: topic.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                        ForEach(Array(topic.points.enumerated()), id: \.offset) { _, p in
                            Text(verbatim: "· " + p).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }

    private var ling: LingClient { model.ling }

    @ViewBuilder
    private func noteList(_ title: String, icon: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: title.uppercased()).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Palette.tertiary)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: icon).font(.system(size: 9)).foregroundStyle(Color(red: 0.23, green: 0.51, blue: 0.96))
                        Text(verbatim: item).font(.system(size: 12)).foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
        }
    }

    // MARK: Call app microphone

    /// Apps people call from (browsers for Meet). Not Snart itself, nor a dictation app reading the
    /// same virtual mic, which would read as "hears your translation" when nobody does.
    static let callApps: Set<String> = MicUsers.meetingApps.union([
        "net.whatsapp.WhatsApp", "com.apple.FaceTime", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop", "com.skype.skype",
        "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.Browser",
    ])

    /// Whether the call app takes its microphone from Snart: if it reads another mic, the other
    /// side never hears the translation, and nothing else on screen would say so.
    private var micStrip: AnyView? {
        let calls = model.micUsers.filter { Self.callApps.contains($0.bundleID) }
        let wrong = calls.first { if case .otherMic = $0.state { return true } else { return false } }
        // The WhatsApp app (built from its iPhone app) lists no virtual microphones: say what works instead.
        if let wrong, wrong.bundleID == "net.whatsapp.WhatsApp" {
            return AnyView(strip(icon: "exclamationmark.triangle.fill", color: Palette.warn, fill: Palette.warnPale,
                                 text: "The WhatsApp app can't use Snart's mic. Call from web.whatsapp.com in Chrome, mic set to BlackHole 2ch."))
        }
        if let wrong, case .otherMic(let device) = wrong.state {
            return AnyView(strip(icon: "exclamationmark.triangle.fill", color: Palette.warn, fill: Palette.warnPale,
                                 text: "\(wrong.name) is on \(device): they can't hear you. Pick BlackHole 2ch as its mic."))
        }
        if let ok = calls.first(where: { $0.state == .virtualMic }) {
            return AnyView(strip(icon: "checkmark.circle.fill", color: Palette.ok, fill: Palette.okPale,
                                 text: "\(ok.name) hears your translation"))
        }
        return nil
    }

    /// "Didn't catch any English": a one-click switch of your language, or dismiss.
    private var misheardStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "questionmark.bubble").font(.system(size: 10)).foregroundStyle(Palette.warn)
            Text(verbatim: "That didn't sound like \(myName). Switch?").font(.system(size: 10.5))
                .foregroundStyle(Palette.ink).lineLimit(2)
            Spacer(minLength: 4)
            Menu {
                ForEach(sourceLanguages.filter { $0.code != model.myCode }, id: \.code) { l in
                    Button("I speak \(l.name)") {
                        model.setLanguages(mine: l.code, theirs: model.theirCode == l.code ? model.myCode : model.theirCode)
                        model.misheardAt = nil
                    }
                }
            } label: {
                Text(verbatim: "Switch").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.brand)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            Button { model.misheardAt = nil } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.warnPale.opacity(0.8)))
        .task(id: model.misheardAt) {
            try? await Task.sleep(for: .seconds(20))
            model.misheardAt = nil
        }
    }

    /// The account stopped the meeting: what happened and the one thing to do, calm, dismissable.
    private func accountStrip(_ notice: AccountNotice) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
            Text(verbatim: notice.text).font(.system(size: 10.5)).foregroundStyle(Palette.ink).lineLimit(1)
            Spacer(minLength: 4)
            if !notice.action.isEmpty {
                Button { model.accountAction(notice) } label: {
                    Text(verbatim: notice.action).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.brand)
                }
                .buttonStyle(.plain).fixedSize()
            }
            Button { model.accountNotice = nil } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.85), lineWidth: 0.6))
    }

    private func strip(icon: String, color: Color, fill: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(color).padding(.top, 1)
            Text(verbatim: text).font(.system(size: 10.5)).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill.opacity(0.8)))
    }

    // MARK: Talk

    @ViewBuilder
    private var footer: some View {
        if model.endAsked && callOpen { endConfirm } else { talkRow }
    }

    /// "End meeting?" in place of the talk line: keeping going is the easy, default answer.
    private var endConfirm: some View {
        HStack(spacing: 8) {
            Text(verbatim: "End the call? Your notes will be ready in a moment.").font(.system(size: 11)).foregroundStyle(Palette.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button { model.endAsked = false } label: {
                Text(verbatim: "Keep going").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink)
                    .padding(.horizontal, 10).frame(height: 24).modifier(Bead()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            Button {
                model.endAsked = false
                model.stop()
            } label: {
                Text(verbatim: "End call").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Capsule().fill(Palette.warn))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(height: 26)
    }

    private var talkRow: some View {
        HStack(spacing: 8) {
            if !typing { talkMode }
            Group { if typing { typeField } else { speakPill } }
                .padding(.horizontal, 10).frame(height: 26)
                .modifier(Bead())
            if running {
                roundButton("pause.fill", help: "Pause. The call stays open") { model.pause() }
            } else if model.paused {
                roundButton("play.fill", help: "Resume", fill: Palette.accent) { model.setRunning(true) }
            } else if showsTranscript {
                roundButton("play.fill", help: "Start a new call", fill: Palette.accent) { model.setRunning(true) }
            }
            if callOpen {
                // Nothing said yet: nothing to lose, so no question.
                roundButton("stop.fill", help: "End call") { model.requestStop() }
            }
        }
    }

    private var speakPill: some View {
        HStack(spacing: 6) {
            Image(systemName: speakIcon).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(model.speakPhase == .idle ? Palette.tertiary : Palette.accent)
            Text(verbatim: speakLine).font(.system(size: 11))
                .foregroundStyle(model.speakPhase == .idle ? Palette.secondary : Palette.ink)
                .lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            if callOpen, settings.speakEnabled {
                Button {
                    typing = true
                    model.liveWindow.takeKeys()
                    typingFocused = true
                } label: {
                    Image(systemName: "keyboard").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.secondary)
                        .frame(width: 18, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Type instead. They hear it in \(theirName), in your voice")
            }
        }
    }

    /// Return sends and keeps the field for the next line; Escape or the cross goes back to talking.
    private var typeField: some View {
        HStack(spacing: 6) {
            TextField("Type. They hear it in \(theirName)", text: $typed)
                .textFieldStyle(.plain).font(.system(size: 11))
                .focused($typingFocused)
                .onSubmit {
                    guard callOpen else { return }
                    if model.speak.sayTyped(typed) { typed = "" }
                    typingFocused = true
                }
                .onExitCommand { typing = false }
            Button { typing = false } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.secondary)
                    .frame(width: 16, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back to talking")
        }
        .onChange(of: callOpen) { _, open in if !open { typing = false } }
    }

    private func roundButton(_ icon: String, help: String, fill: Color = Palette.ink.opacity(0.85), action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 9)).foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// How you talk, always in sight: hold the key, or hands-free (the mic stays open while
    /// listening, which is why it shows here and not only in settings).
    private var talkMode: some View {
        // Hands-free first: the wave, moving while it listens (as Gemini's does), then the talk key.
        HStack(spacing: 1) {
            modeButton("waveform", on: settings.speakHandsFree, live: settings.speakHandsFree && running,
                       help: "Hands-free: just talk. Snart speaks when you pause.") {
                settings.speakHandsFree = true
            }
            modeButton("option", on: !settings.speakHandsFree, help: "Hold right ⌥ and talk") { settings.speakHandsFree = false }
        }
        .padding(2)
        .modifier(Bead())
    }

    private func modeButton(_ icon: String, on: Bool, live: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: live)
                .foregroundStyle(on ? Color.white : Palette.secondary)
                .frame(width: 24, height: 22)
                .background(Capsule().fill(on ? Palette.ink.opacity(0.85) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var speakIcon: String {
        switch model.speakPhase {
        case .idle: settings.speakHandsFree ? "mic" : "option"
        case .listening: "mic.fill"
        case .translating: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        }
    }

    private var speakLine: String {
        switch model.speakPhase {
        case .idle:
            if model.liveOn {
                return model.liveMine.isEmpty ? "Live: just talk, they hear you in \(theirName)" : model.liveMine
            }
            if model.paused { return "Paused" }
            // The room mic and hands-free share your microphone: in-person mode pauses hands-free.
            if settings.speakHandsFree, settings.hearsRoom, running {
                return "Hands-free is paused: In-person mode uses the mic. Hold right ⌥"
            }
            // Short: the row also holds the switch and the buttons, and the pair is in the header.
            if settings.speakHandsFree {
                return running ? "Just talk" : "Press Start, then just talk"
            }
            return "Hold right ⌥ and talk"
        case .listening: return model.liveSource.isEmpty ? "Go ahead, Snart is listening" : model.liveSource
        case .translating: return "Translating…"
        case .speaking: return model.liveTranslation.isEmpty ? "Speaking \(theirName)…" : model.liveTranslation
        }
    }
}
