// Copyright 2026 CognivexAI. Apache License 2.0.
import SwiftUI

/// Sign in with an email code: email, "Email me a code", the 6 digits, signed in. Used by setup's keys
/// step and the AI Service page; each draws it in its own rows.
struct SnartSignIn: View {
    @ObservedObject var account: SnartAccount
    /// A button in the look of the page around it.
    /// The grey line under the email field before a code is sent.
    var hint = "Free: 30 minutes a month. No keys needed."
    var button: (String, Bool, @escaping () -> Void) -> AnyView

    @State private var email = UserDefaults.standard.string(forKey: "snartLastEmail") ?? ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !sent {
                HStack(spacing: 8) {
                    TextField("you@example.com", text: $email).textFieldStyle(.roundedBorder)
                        .textContentType(.emailAddress)
                        .onSubmit(send)
                    button(busy ? "Sending…" : "Email me a code", !email.contains("@") || busy, send)
                }
            } else {
                HStack(spacing: 8) {
                    TextField("Code from your email", text: $code).textFieldStyle(.roundedBorder)
                        .font(.system(size: 13).monospacedDigit())
                        // Digits only, but never signs in by itself: a pasted code waits for "Sign in".
                        .onChange(of: code) { _, v in
                            let digits = String(v.filter(\.isNumber).prefix(6))
                            if digits != v { code = digits }
                        }
                        .onSubmit(verify)
                    button(busy ? "Checking…" : "Sign in", code.count != 6 || busy, verify)
                }
            }
            HStack(spacing: 6) {
                Text(verbatim: problem ?? (sent ? Self.sentLine(email) : hint))
                    .font(.system(size: 11)).foregroundStyle(problem == nil ? Palette.tertiary : Palette.warn)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if sent {
                    Button("Use another email") { sent = false; code = ""; problem = nil }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                }
            }
            Text(Self.agreement)
                .font(.system(size: 11)).foregroundStyle(Palette.tertiary).tint(Palette.secondary)
        }
    }

    private func send() {
        guard email.contains("@"), !busy else { return }
        busy = true
        problem = nil
        Task {
            let failure = await account.start(email: email)
            busy = false
            if let failure { problem = Self.say(failure); return }
            UserDefaults.standard.set(email.trimmingCharacters(in: .whitespaces), forKey: "snartLastEmail")
            sent = true
        }
    }

    private func verify() {
        guard code.count == 6, !busy else { return }
        busy = true
        problem = nil
        Task {
            let failure = await account.verify(email: email, code: code)
            busy = false
            if let failure { problem = Self.say(failure); code = "" }
        }
    }

    static func say(_ failure: SnartAPI.Failure) -> String {
        switch failure {
        case .badEmail: "That email doesn't look right."
        case .disposableEmail: "Please use an email you keep."
        case .tooMany: "Too many tries. Wait a few minutes."
        case .badCode: "That code didn't work. Check it, or send a new one."
        case .badDevice: "This Mac can't be signed in. Try again later."
        case .serviceFailed("mail_failed"): "We couldn't send the email. Try again in a moment."
        case .network, .http: "Can't reach Snart right now. Try again in a moment."
        default: "That didn't work. Try again."
        }
    }

    /// Under the form: signing in is agreeing to the terms, both pages a click away.
    static let agreement: AttributedString = {
        let text = "By signing in you agree to the [Terms](\(Support.terms.absoluteString)) and [Privacy Policy](\(Support.privacy.absoluteString))."
        return (try? AttributedString(markdown: text)) ?? AttributedString("By signing in you agree to the Terms and Privacy Policy.")
    }()

    /// First-time codes often land in spam: say where to look before they give up.
    static func sentLine(_ email: String) -> String { "Code sent to \(email). Not there? Check spam." }
}
