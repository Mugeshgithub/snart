// Copyright 2026 CognivexAI. Apache License 2.0.
import SwiftUI

/// Settings › AI Service's first card: sign in, or who is signed in, the plan and the minutes left.
struct AccountCard: View {
    @ObservedObject var account: SnartAccount
    @State private var signingIn = false

    var body: some View {
        SettingsCard {
            if account.signedIn { signedIn } else { signedOut }
        }
        .onAppear { Task { await account.refresh() } }
    }

    private var signedOut: some View {
        VStack(spacing: 0) {
            SettingsRow(title: "Snart account", detail: signingIn ? nil : "Sign in: free 30 min a month, no keys", divider: false) {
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
                    if account.plan == .free { SoftButton("Upgrade", dark: true) { account.checkout(.pro) } }
                    SoftButton("Buy an hour") { account.checkout(.hour) }
                }
            }
            HStack(spacing: 8) {
                Text(account.plan == .free ? "Pro is €12 a month: 4 hours and your own voice. Extra hours €3."
                                           : "4 hours a month and your own voice. Extra hours €3.")
                    .font(.system(size: 11)).foregroundStyle(Palette.tertiary).lineLimit(1)
                Spacer(minLength: 8)
                Button("Sign out") { account.signOut() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 16).frame(minHeight: 36)
        }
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
            Text(verbatim: "\(m) min left").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Palette.secondary)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 7).frame(height: 18)
                .background(Capsule().fill(Color.white.opacity(0.55)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 0.6))
                .help("Minutes left on your Snart plan this month")
        }
    }
}
