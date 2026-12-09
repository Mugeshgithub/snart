// Copyright 2026 CognivexAI. Apache License 2.0.
import SwiftUI

/// Settings › AI Service's first card: sign in, or who is signed in, the plan and the minutes left.
struct AccountCard: View {
    @ObservedObject var account: SnartAccount
    @State private var signingIn = false
    @State private var deleteAccount = false
    /// Signing out asks first: it stops Snart's translation and voice here until the next sign-in.
    @State private var confirmSignOut: SignOut?

    enum SignOut: Identifiable { case here, everywhere; var id: Self { self } }
    @State private var confirmCancelPro = false
    @State private var proBusy = false
    @State private var proNote: String?

    var body: some View {
        SettingsCard {
            if account.signedIn { signedIn } else { signedOut }
        }
        .onAppear { Task { await account.refresh() } }
    }

    private var signedOut: some View {
        VStack(spacing: 0) {
            SettingsRow(title: "Snart account", detail: signingIn ? nil : "Sign in and get 30 free minutes a month", divider: false) {
                if signingIn {
                    Button("Cancel") { signingIn = false }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                } else {
                    SoftButton("Sign in", dark: true) { signingIn = true }
                }
            }
            if signingIn {
                SnartSignIn(account: account) { title, disabled, action in
                    AnyView(SoftButton(title, dark: true, action: action).disabled(disabled).opacity(disabled ? 0.5 : 1))
                }
                .font(.system(size: 13))
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
    }

    private var signedIn: some View {
        VStack(spacing: 0) {
            SettingsRow(title: account.email ?? "Signed in", detail: Self.line(plan: account.plan, minutes: account.minutesLeft)) {
                HStack(spacing: 6) {
                    if account.plan == .free { SoftButton("Go Pro", dark: true) { account.checkout(.pro) } }
                    SoftButton("Add 30 min · €3") { account.checkout(.hour) }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if let note = account.checkoutNote {
                    Text(verbatim: note).font(.system(size: 11))
                        .foregroundStyle(note == SnartAccount.opening ? Palette.secondary : Palette.warn).lineLimit(1)
                } else if account.plan == .pro {
                    // Pro: when it renews or ends, and the way out (or back), in one quiet line.
                    HStack(spacing: 8) {
                        Text(verbatim: proNote ?? Self.proLine(endsAt: account.proEndsAt))
                            .font(.system(size: 11)).foregroundStyle(proNote == nil ? Palette.tertiary : Palette.warn).lineLimit(1)
                        Spacer(minLength: 8)
                        if account.proEndsAt != nil {
                            SoftButton(proBusy ? "Keeping…" : "Keep Pro", dark: true) { setPro(keep: true) }.disabled(proBusy)
                        } else {
                            footerButton("Cancel Pro", quiet: true) { confirmCancelPro = true }
                        }
                    }
                } else {
                    Text("Pro is €12 a month: 3 hours and your own voice. 30 extra minutes €3.")
                        .font(.system(size: 11)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
                // Quiet text buttons: leaving is always possible, never the loud choice.
                HStack(spacing: 6) {
                    footerButton("Sign out") { confirmSignOut = .here }
                    Text(verbatim: "·").font(.system(size: 12)).foregroundStyle(Palette.tertiary)
                    footerButton("Sign out everywhere") { confirmSignOut = .everywhere }
                    Spacer(minLength: 8)
                    footerButton("Delete my account", quiet: true) { deleteAccount = true }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .sheet(isPresented: $deleteAccount) { DeleteAccountView(account: account) { deleteAccount = false } }
        .sheet(isPresented: $confirmCancelPro) {
            CancelProView(endsHint: Self.renewHint) {
                confirmCancelPro = false
                setPro(keep: false)
            } cancel: { confirmCancelPro = false }
        }
        .sheet(item: $confirmSignOut) { which in
            SignOutView(email: account.email, everywhere: which == .everywhere) {
                account.signOut(everywhere: which == .everywhere)
                confirmSignOut = nil
            } cancel: { confirmSignOut = nil }
        }
    }

    private func footerButton(_ title: String, quiet: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(quiet ? Palette.tertiary : Palette.secondary)
    }

    private func setPro(keep: Bool) {
        proBusy = true
        proNote = nil
        Task {
            proNote = await account.cancelPro(keep: keep)
            proBusy = false
        }
    }

    static let renewHint = "You keep Pro until the end of the month you paid for. No more charges after that."

    /// "Renews every month. 30 extra minutes €3." or "Pro until 2 Jan, then Free. It won't renew."
    static func proLine(endsAt: Date?) -> String {
        guard let endsAt else { return "Renews every month. 30 extra minutes €3." }
        return "Pro until \(endsAt.formatted(.dateTime.day().month(.abbreviated))), then Free. It won't renew."
    }

    /// "Free · 24 min left this month".
    static func line(plan: SnartMe.Plan, minutes: Int?) -> String {
        let name = plan == .pro ? "Pro" : "Free"
        guard let minutes else { return name }
        if minutes >= 120 {
            let h = minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
            return "\(name) · \(h) left this month"
        }
        return "\(name) · \(minutes) min left this month"
    }
}

/// The bubble's "12 min left": only signed in, and only under 10 minutes.
struct MinutesLeftPill: View {
    @ObservedObject var account: SnartAccount

    static func shows(signedIn: Bool, secondsLeft: Int?) -> Bool {
        guard signedIn, let s = secondsLeft else { return false }
        return s > 0 && s < 600
    }

    var body: some View {
        if Self.shows(signedIn: account.signedIn, secondsLeft: account.secondsLeft), let m = account.minutesLeft {
            Text(verbatim: "\(m) min left this month").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Palette.secondary)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 7).frame(height: 18)
                .background(Capsule().fill(Color.white.opacity(0.55)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 0.6))
                .help("Minutes left on your Snart plan this month")
        }
    }
}

/// "Cancel Pro?": what happens, before anything is changed at Stripe.
struct CancelProView: View {
    let endsHint: String
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Cancel Pro?").font(.system(size: 18, weight: .bold))
            Text(verbatim: endsHint + " Your own voice is kept for 30 days after Pro ends, then deleted. Come back to Pro before then to keep it.")
                .font(.system(size: 12.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button("Keep Pro", action: cancel)
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    .keyboardShortcut(.cancelAction)
                SoftButton("Cancel Pro", dark: true, action: confirm)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .foregroundStyle(Palette.ink)
    }
}

/// "Sign out?": what stops here (or on every device), so leaving is a decision, not a slip.
struct SignOutView: View {
    let email: String?
    let everywhere: Bool
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: everywhere ? "Sign out everywhere?" : "Sign out of Snart?").font(.system(size: 18, weight: .bold))
            Text(verbatim: Self.detail(email: email, everywhere: everywhere))
                .font(.system(size: 12.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button("Cancel", action: cancel)
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    .keyboardShortcut(.cancelAction)
                SoftButton("Sign out", dark: true, action: confirm)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .foregroundStyle(Palette.ink)
    }

    static func detail(email: String?, everywhere: Bool) -> String {
        let who = email.map { " as \($0)" } ?? ""
        return everywhere
            ? "Every Mac and PC signed in\(who) is signed out. Your plan and minutes stay with your account."
            : "You're signed in\(who). Snart stops translating with your plan on this Mac until you sign in again or add your own keys."
    }
}

/// "Delete my account": the account, its voice and its subscription, gone for good; then signed out here.
struct DeleteAccountView: View {
    @ObservedObject var account: SnartAccount
    let close: () -> Void
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Delete your account?").font(.system(size: 18, weight: .bold))
            Text(verbatim: "This deletes your Snart account, your voice and your subscription. It can't be undone.")
                .font(.system(size: 12.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text(verbatim: problem ?? "").font(.system(size: 11.5)).foregroundStyle(Palette.warn).lineLimit(2)
                Spacer(minLength: 8)
                Button("Cancel") { close() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    .keyboardShortcut(.cancelAction)
                Button {
                    busy = true
                    problem = nil
                    Task {
                        let failure = await account.deleteAccount()
                        busy = false
                        if let failure { problem = Self.say(failure) } else { close() }
                    }
                } label: {
                    Text(verbatim: busy ? "Deleting…" : "Delete my account").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(Capsule().fill(Palette.warn))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .foregroundStyle(Palette.ink)
    }

    static func say(_ failure: SnartAPI.Failure) -> String {
        switch failure {
        case .busy: "It's already being deleted. Wait a moment."
        case .signedOut: "You're signed out. Sign in again to delete it."
        default: "Your account wasn't deleted. Try again in a moment."
        }
    }
}
