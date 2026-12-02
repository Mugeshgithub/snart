import Foundation
import Testing
@testable import Cicada

@Suite struct SupportTests {
    @Test func mailGoesToSupportWithVersionAndMac() throws {
        let url = Support.mail(version: "0.2.0", os: "Version 15.1 (Build 24B83)")
        #expect(url.scheme == "mailto")
        let c = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(c.path == "hello@cognivexai.eu")
        let items = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["subject"] == "Snart 0.2.0 feedback")
        #expect(items["body"]?.hasSuffix("Snart 0.2.0 beta, macOS Version 15.1 (Build 24B83)") == true)
        // Spaces and line breaks encoded: Mail opens it as written.
        #expect(!url.absoluteString.contains(" "))
    }

    @Test func legalPagesAreSnartsOwn() {
        #expect(Support.privacy.absoluteString == "https://snart.cognivexai.eu/privacy")
        #expect(Support.terms.absoluteString == "https://snart.cognivexai.eu/terms")
        #expect(AboutPanel.website == Support.site)
    }

    @Test func signInSaysWhatWentWrong() {
        #expect(SnartSignIn.say(.serviceFailed("mail_failed")) == "We couldn't send the email. Try again in a moment.")
        #expect(SnartSignIn.say(.tooMany).contains("Wait"))
        #expect(SnartSignIn.say(.network).contains("Can't reach Snart"))
        #expect(SnartSignIn.sentLine("a@b.eu").contains("spam"))
        // The terms under the form: the words, and both pages as links.
        let agreement = SnartSignIn.agreement
        #expect(String(agreement.characters) == "By signing in you agree to the Terms and Privacy Policy.")
        let links = agreement.runs.compactMap(\.link)
        #expect(links == [Support.terms, Support.privacy])
    }
}
