// Copyright 2026 CognivexAI. Apache License 2.0.
import SwiftUI

/// Settings › 声音, the whole of interpreting in this build: the virtual mic (until it is
/// installed), which of English and French is yours, the talk key or hands-free, and the user's
/// own ElevenLabs voice.
struct VoiceSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var installer: VirtualMicInstaller
    @ObservedObject private var account = SnartAccount.shared
    /// Signed in on Free and "Your own clone" picked: say it comes with Pro.
    @State private var cloneAsked = false
    /// Pro: "Create your voice" and "Delete my voice".
    @State private var cloneSheet = false
    @State private var deleteSheet = false

    @State private var key = ""
    @State private var voice = ElevenLabs.voice ?? ""
    /// Bumped on save so the card reads the stored key again.
    @State private var version = 0
    @State private var saved = false
    /// "Your own clone" is picked: the Voice ID field shows.
    @State private var ownClone = !(ElevenLabs.voice.map(ElevenLabs.isStock) ?? true)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.virtualMic == nil {
                SettingsCard { MicSetupCard(installer: installer, deviceName: nil) }
            }
            SettingsCard {
                SettingsRow(title: "I speak", detail: "You read this, and speak it") {
                    PillMenu(value: Self.name(model.myCode), options: Self.languages) { model.setLanguages(mine: $0, theirs: model.theirCode) }
                }
                SettingsRow(title: "They speak", detail: tamilNote ?? "They hear you in this, in your voice") {
                    PillMenu(value: Self.name(model.theirCode), options: Self.languages) { model.setLanguages(mine: model.myCode, theirs: $0) }
                }
                SettingsRow(title: "Hold to talk") { ShortcutField(model: model, role: .talk) }
                // Where the translated voice goes: Snart's own virtual mic unless changed here.
                SettingsRow(title: "Voice goes to", detail: macMicDetail) {
                    if !macMicMatches {
                        SoftButton("Switch") { model.switchSystemMic() }
                    }
                    PillMenu(value: outputName, options: [("", automaticOutput)] + model.outputs.filter(\.isVirtualMic).map { ($0.uid, $0.name) }
                             + [(SpeakEngine.outLoudChoice, Self.outLoudName)]) {
                        settings.speakOutput = $0
                        model.applySystemMic()
                    }
                }
                SettingsRow(title: "Try a sentence", detail: "Say one line and hear what they will hear, before a call") {
                    SoftButton("Try") { model.speakTestShown = true }
                        .disabled(model.virtualMic == nil)
                }
                SettingsRow(title: "Hands-free", detail: "No key: it speaks for you after a short pause. Best with headphones.",
                            divider: settings.speakHandsFree) {
                    Toggle("Hands-free", isOn: $settings.speakHandsFree)
                        .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Palette.brand)
                }
                if settings.speakHandsFree {
                    SettingsRow(title: "Pause before sending", detail: "How long a silence ends your turn") {
                        PillMenu(value: Self.pauses.first { $0.0 == settings.handsFreePause }?.1 ?? "Normal (1.6 s)",
                                 options: Self.pauses.map { (String($0.0), $0.1) }) {
                            settings.handsFreePause = Double($0) ?? 1.6
                            model.speak.refreshHandsFree()
                        }
                    }
                    SettingsRow(title: "Keep the line alive", detail: "A quiet \u{201C}euh\u{2026}\u{201D} in your voice while a long answer is still coming",
                                divider: false) {
                        Toggle("Keep the line alive", isOn: $settings.keepLineAlive)
                            .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Palette.brand)
                    }
                }
            }
            SettingsCard { liveRows }
            Text(account.signedIn ? "Your voice" : "ElevenLabs").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.secondary)
                .padding(.top, 4)
            SettingsCard { if account.signedIn { snartVoice } else { eleven } }
        }
        .sheet(isPresented: $model.speakTestShown) {
            SpeakTestView(model: model, tester: model.speakTester) {
                if model.speakTester.busy { model.speakTester.cancel() }
                model.speakTestShown = false
            }
        }
    }

    /// "Automatic (BlackHole 2ch)": the device chosen when none is (`AudioDevices.preferredVirtual`).
    private var automaticOutput: String {
        AudioDevices.preferredVirtual(model.outputs, channels: AudioDevices.outputChannels).map { "Automatic (\($0.name))" } ?? "Automatic"
    }
    static let outLoudName = "Out loud, for people next to you"
    private var outputName: String {
        if model.speak.outLoud { return Self.outLoudName }
        return model.outputs.first { !settings.speakOutput.isEmpty && $0.uid == settings.speakOutput }?.name ?? automaticOutput
    }

    /// The Mac's mic is what a call in the browser hears: it must be the device the voice goes to.
    /// Re-read on each redraw (the model polls the system mic, so a change shows within seconds).
    private var macMicMatches: Bool {
        if model.speak.outLoud { return true }
        guard let voice = model.speak.outputDevice() else { return true }
        return AudioDevices.defaultInput?.uid == voice.uid
    }
    private var macMicDetail: String {
        if model.speak.outLoud { return "Your Mac says it in their language on \(model.speak.outputDevice()?.name ?? "its speakers"). Take headphones off" }
        guard let voice = model.speak.outputDevice() else { return "Your call app's mic must be this too" }
        if macMicMatches { return "Your Mac's mic is \(voice.name) too. In Chrome, check the mic icon in the address bar" }
        return "Your Mac's mic is \(AudioDevices.defaultInput?.name ?? "something else"), so the call won't hear you"
    }

    static let pauses: [(Double, String)] = [(0.8, "Short (0.8 s)"), (1.6, "Normal (1.6 s)"), (2.5, "Long (2.5 s)")]

    static let languages = sourceLanguages.map { ($0.code, $0.name) }
    static func name(_ code: String) -> String { sourceLanguages.first { $0.code == code }?.name ?? code }

    /// Tamil, Vietnamese, Hindi and the other Indian languages can't be heard on the Mac: ElevenLabs does it, so it needs the key below.
    private var tamilNote: String? {
        guard let lang = [model.myCode, model.theirCode].compactMap({ c in sourceLanguages.first { $0.code == c && $0.cloud } }).first
        else { return nil }
        return ElevenLabs.configured && version >= 0 ? "\(lang.name) is heard by ElevenLabs" : "\(lang.name) needs your ElevenLabs key below"
    }

    private static let clone = "clone"
    private var voiceName: String {
        if ownClone { return "Your own clone" }
        return ElevenLabs.stock.first { $0.id == voice }?.name ?? "Choose a voice"
    }

    // MARK: Live mode

    @ViewBuilder private var liveRows: some View {
        let style = SpeechStyle(rawValue: settings.speechStyle) ?? .clean
        SettingsRow(title: "Live mode (beta)", detail: liveDetail, divider: settings.liveMode) {
            Toggle("Live mode", isOn: $settings.liveMode)
                .toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Palette.brand)
        }
        if settings.liveMode {
            SettingsRow(title: "Speech style", detail: style.detail, divider: false) {
                PillMenu(value: style.title, options: SpeechStyle.allCases.map { ($0.rawValue, $0.title) }) { settings.speechStyle = $0 }
            }
        }
    }

    private var liveDetail: String {
        if account.signedIn { return "Works with your own ElevenLabs key for now" }
        if ElevenLabs.key == nil && version >= 0 { return "Needs your ElevenLabs key below" }
        return "Translates while people talk and finds each language by itself. Hands-free."
    }

    // MARK: Signed in

    /// Signed in to Snart: no key, one of the six voices, or the user's clone on Pro.
    private var snartVoice: some View {
        // As `SnartAccount.voice` resolves it: a stock voice, the clone on Pro, else the first.
        let picked = account.pickedVoice
        let clone = account.plan == .pro && account.cloneVoiceId != nil && picked == account.cloneVoiceId
        let name = ElevenLabs.stock.first { $0.id == picked }?.name ?? ElevenLabs.stock[0].name
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Palette.ok).frame(width: 7, height: 7)
                Text(clone ? L("对方听到你自己的声音") : "They hear you as \(name.components(separatedBy: " · ")[0])")
                    .font(.system(size: 13)).foregroundStyle(Palette.ink)
                Spacer()
                SoftButton(model.previewing == ElevenLabs.id ? L("播放中…") : L("试听")) {
                    model.previewVoice(ElevenLabs.id, language: model.theirCode)
                }
                .disabled(model.previewing != nil)
            }
            HStack(spacing: 10) {
                Text("Voice").font(.system(size: 12)).foregroundStyle(Palette.secondary).frame(width: 64, alignment: .leading)
                PillMenu(value: clone || cloneAsked ? "Your own clone" : name,
                         options: ElevenLabs.stock.map { ($0.id, $0.name) } + [(Self.clone, account.plan == .pro ? "Your own clone" : "Your own clone · Pro")]) { id in
                    if id == Self.clone {
                        if account.plan == .pro, let c = account.cloneVoiceId { account.choose(voice: c); cloneAsked = false }
                        else if account.plan == .pro || !account.hasClone { cloneSheet = true; return }
                        else { cloneAsked = true }
                    } else {
                        account.choose(voice: id)
                        cloneAsked = false
                    }
                    model.setVoiceEverywhere(ElevenLabs.id, also: model.theirCode)
                }
                Spacer()
            }
            if account.plan == .pro {
                ownVoiceRow
            } else if Self.showsKeptClone(plan: account.plan, hasClone: account.hasClone) {
                keptCloneRow
            } else if cloneAsked && !clone {
                HStack(spacing: 10) {
                    Text("Record your voice and hear it free. Calls with it need Pro.")
                        .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                    Spacer()
                    SoftButton("Create your voice", dark: true) { cloneSheet = true }
                }
            }
        }
        .font(.system(size: 13))
        .padding(16)
        .sheet(isPresented: $cloneSheet) { CloneVoiceSheet(model: model) { cloneSheet = false } }
        .sheet(isPresented: $deleteSheet) { DeleteVoiceView(account: account) { deleteSheet = false } }
    }

    /// Free with a clone (made on Free, or kept from Pro): they can hear it, calls with it need Pro. The
    /// server deletes it 7 days after it was made, or 30 after Pro ended (the privacy policy).
    static func showsKeptClone(plan: SnartMe.Plan, hasClone: Bool) -> Bool { plan == .free && hasClone }

    private var keptCloneRow: some View {
        HStack(spacing: 10) {
            Text("Your voice is saved. Calls with it need Pro.")
                .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            Spacer()
            Button("Delete my voice") { deleteSheet = true }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            SoftButton(model.previewing == "own" ? L("播放中…") : "Hear it") { model.previewOwnVoice(language: model.theirCode) }
                .disabled(model.previewing != nil)
            SoftButton("Go Pro", dark: true) { account.checkout(.pro) }
        }
    }

    /// Pro: make the clone, or record it again and delete it.
    private var ownVoiceRow: some View {
        HStack(spacing: 10) {
            Text(account.cloneVoiceId == nil ? "Record a minute and they hear your own voice." : "Your own voice is ready.")
                .font(.system(size: 12)).foregroundStyle(Palette.tertiary)
            Spacer()
            if account.cloneVoiceId == nil {
                SoftButton("Create your voice", dark: true) { cloneSheet = true }
            } else {
                Button("Delete my voice") { deleteSheet = true }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                SoftButton("Record again") { cloneSheet = true }
            }
        }
    }

    private var eleven: some View {
        let ready = ElevenLabs.configured && version >= 0
        let changed = !key.isEmpty || voice.trimmingCharacters(in: .whitespaces) != (ElevenLabs.voice ?? "")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(ready ? Palette.ok : Palette.placeholder).frame(width: 7, height: 7)
                Text(ready ? (ElevenLabs.isStock(ElevenLabs.voice) ? "They hear you as \(voiceName.components(separatedBy: " · ")[0])" : L("对方听到你自己的声音")) : "Add your key and pick a voice")
                    .font(.system(size: 13)).foregroundStyle(Palette.ink)
                Spacer()
                if ready {
                    SoftButton(model.previewing == ElevenLabs.id ? L("播放中…") : L("试听")) {
                        model.previewVoice(ElevenLabs.id, language: model.theirCode)
                    }
                    .disabled(model.previewing != nil)
                }
            }
            HStack(spacing: 10) {
                Text("API key").font(.system(size: 12)).foregroundStyle(Palette.secondary).frame(width: 64, alignment: .leading)
                SecureField(ready ? L("已保存 · 留空则不变") : "sk_…", text: $key)
            }
            HStack(spacing: 10) {
                Text("Voice").font(.system(size: 12)).foregroundStyle(Palette.secondary).frame(width: 64, alignment: .leading)
                PillMenu(value: voiceName, options: ElevenLabs.stock.map { ($0.id, $0.name) } + [(Self.clone, "Your own clone")]) { picked in
                    ownClone = picked == Self.clone
                    voice = ownClone ? (ElevenLabs.isStock(ElevenLabs.voice) ? "" : ElevenLabs.voice ?? "") : picked
                }
                Spacer()
            }
            if ownClone {
                HStack(spacing: 10) {
                    Text("Voice ID").font(.system(size: 12)).foregroundStyle(Palette.secondary).frame(width: 64, alignment: .leading)
                    TextField("Voice ID of your clone", text: $voice)
                }
            }
            HStack {
                if saved && !changed { Text("已保存").font(.system(size: 12)).foregroundStyle(Palette.secondary) }
                Spacer()
                SoftButton(L("保存"), dark: true) {
                    guard ElevenLabs.save(key: key, voice: voice) else { return }
                    key = ""
                    version += 1
                    saved = true
                    model.setVoiceEverywhere(ElevenLabs.id, also: "fr")
                }
                .disabled(!changed || voice.trimmingCharacters(in: .whitespaces).isEmpty || (!ready && key.isEmpty))
            }
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13))
        .padding(16)
    }
}
