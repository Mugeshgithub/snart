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
}
