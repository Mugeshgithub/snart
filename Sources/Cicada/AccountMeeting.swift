// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// Why a meeting stopped for the account: one line in the bubble with what to do next.
enum AccountNotice: Equatable {
    case outOfMinutes(SnartMe.Plan)
    case signedOut

    var text: String {
        switch self {
        case .outOfMinutes(.free): "Your free minutes are used up."
        case .outOfMinutes(.pro): "Your hours are used up."
        case .signedOut: "Signed out of Snart."
        }
    }

    var action: String {
        switch self {
        case .outOfMinutes(.free): "Upgrade"
        case .outOfMinutes(.pro): "Buy an hour"
        case .signedOut: "Sign in"
        }
    }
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
        accountChanged()
        if SnartAccount.routes { Task { await account.refresh() } }
    }

    /// The check-in loop runs only while signed in.
    private func accountChanged() {
        meterTask?.cancel()
        meterTask = nil
        meter.end()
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

    private func meterTick() {
        guard let id = meter.tick(active: interpreting, now: Date()) else { return }
        Task { await account.beat(id) }
    }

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
            if self.listen.isRunning {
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
        }
        accountNotice = nil
    }
}
