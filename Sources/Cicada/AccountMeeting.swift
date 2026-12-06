// Copyright 2026 CognivexAI. Apache License 2.0.
import Combine
import Foundation

/// The account in one line in the bubble: why a meeting stopped and what to do next, or a calm
/// word that the service is busy for a moment.
enum AccountNotice: Equatable {
    case outOfMinutes(SnartMe.Plan)
    case signedOut
    /// ElevenLabs or OpenRouter refused (502 upstream): nothing is wrong with the account.
    case busy
    /// Another meeting of this account is open, most likely on the other computer.
    case elsewhere

    var text: String {
        switch self {
        case .outOfMinutes(.free): "Your free minutes are used up."
        case .outOfMinutes(.pro): "Your hours are used up."
        case .signedOut: "Signed out of Snart."
        case .busy: "Snart's service is busy, try again soon."
        case .elsewhere: "Snart is in use on another computer."
        }
    }

    /// Empty: nothing to press, it goes by itself.
    var action: String {
        switch self {
        case .outOfMinutes(.free): "Get more time"
        case .outOfMinutes(.pro): "Add an hour · €3"
        case .signedOut: "Sign in"
        case .busy, .elsewhere: ""
        }
    }

    /// Passing notices clear themselves after a while.
    var passing: Bool { self == .busy || self == .elsewhere }
}

/// The Snart account in the app: which service calls go to, the meeting's check-ins every 30 s,
/// and a calm stop when the minutes run out.
extension AppModel {
    /// What `LingClient` calls with: Snart's server while signed in, else the user's own service.
    var aiConfig: AIConfig { SnartAccount.routes ? .snart : settings.aiConfig }

    /// Interpreting right now: listening to the meeting, or a sentence of yours on its way.
    var interpreting: Bool { running || speakPhase != .idle }

    func wireAccount() {
        account.onChange = { [weak self] in
            guard let self else { return }
            self.applyAIService()
            self.accountChanged()
            self.objectWillChange.send()
        }
        account.onOutOfMinutes = { [weak self] in
            guard let self else { return }
            self.stopForAccount(.outOfMinutes(self.account.plan))
        }
        account.onSignedOut = { [weak self] in
            // Mid-meeting, the user's own keys must not quietly take over: stop and say so.
            guard let self, self.interpreting else { return }
            self.stopForAccount(.signedOut)
        }
        account.onBusy = { [weak self] in self?.passingNotice(.busy) }
        account.onMeetingElsewhere = { [weak self] in self?.passingNotice(.elsewhere) }
        // Interpreting starts: the meeting checks in at once, before the first sentence is sent.
        accountWatch = Publishers.CombineLatest($running, $speakPhase).sink { [weak self] running, phase in
            self?.account.tick(interpreting: running || phase != .idle)
        }
        accountChanged()
        if SnartAccount.routes {
            Task {
                await account.endStaleMeeting()
                await account.refresh()
            }
        }
    }

    /// A notice that goes by itself, never over one that asks for something.
    private func passingNotice(_ notice: AccountNotice) {
        guard accountNotice == nil || accountNotice?.passing == true else { return }
        accountNotice = notice
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if self?.accountNotice == notice { self?.accountNotice = nil }
        }
    }

    /// The check-in loop runs only while signed in.
    private func accountChanged() {
        meterTask?.cancel()
        meterTask = nil
        if SnartAccount.routes {
            accountNotice = accountNotice == .signedOut ? nil : accountNotice
            meterTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.meterTick()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func meterTick() { account.tick(interpreting: interpreting) }

    /// Start pressed with no minutes left: the bubble says why instead.
    func accountBlocksStart(byUser: Bool) -> Bool {
        guard SnartAccount.routes || account.simulated, account.outOfMinutes else { return false }
        accountNotice = .outOfMinutes(account.plan)
        if byUser { liveWindow.show() }
        return true
    }

    /// Stops listening once nothing is being said or spoken: a sentence on its way finishes first,
    /// never cut mid-word (at most 20 s, then it stops anyway).
    func stopForAccount(_ notice: AccountNotice) {
        accountNotice = notice
        liveWindow.show()
        guard !accountStopping else { return }
        accountStopping = true
        Task { [weak self] in
            let deadline = Date().addingTimeInterval(20)
            while let self, self.speakPhase != .idle, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self else { return }
            self.accountStopping = false
            if self.listen.isRunning || self.paused {
                debugLog("snart: meeting stopped (\(notice))")
                self.stop()
            }
        }
    }

    /// The bubble's action beside the notice.
    func accountAction(_ notice: AccountNotice) {
        switch notice {
        case .outOfMinutes(.free): account.checkout(.pro)
        case .outOfMinutes(.pro): account.checkout(.hour)
        case .signedOut: openSettings(.ai)
        case .busy, .elsewhere: break
        }
        accountNotice = nil
    }
}
