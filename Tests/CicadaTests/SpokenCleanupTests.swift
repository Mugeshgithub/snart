@testable import Cicada
import Testing

struct SpokenCleanupTests {
    private func clean(_ s: String, _ lang: String = "en") -> String { SpokenCleanup.clean(s, language: lang) }

    @Test func hesitationSoundsGo() {
        #expect(clean("Um, I think, uh, we should go.") == "I think, we should go.")
        #expect(clean("Euh, je pense que oui.", "fr") == "Je pense que oui.")
        #expect(clean("Ähm, das ist gut.", "de") == "Das ist gut.")
    }

    @Test func wordsThatAreRealWordsStay() {
        // German "er" is "he", "um" a preposition: only English drops them.
        #expect(clean("Er kommt um drei.", "de") == "Er kommt um drei.")
        #expect(clean("Um, er, yes.", "en") == "Yes.")
    }

    @Test func stuttersAndRepeatsCollapse() {
        #expect(clean("I I I want to go") == "I want to go")
        #expect(clean("the the meeting is at three") == "the meeting is at three")
        #expect(clean("we can we can go now") == "we can go now")
        #expect(clean("I w- want it") == "I want it")
    }

    @Test func repeatsMeantForFeelingStay() {
        #expect(clean("It's really, really good!") == "It's really, really good!")
        #expect(clean("No no no, not that one") == "No no no, not that one")
        #expect(clean("Bye bye!") == "Bye bye!")
    }

    @Test func negationsAndNumbersAreNeverTouched() {
        #expect(clean("Never merge a change like this") == "Never merge a change like this")
        #expect(clean("It costs 500 500 dong") == "It costs 500 dong")
        #expect(clean("Send it before Friday, not after.") == "Send it before Friday, not after.")
    }

    @Test func onlyHesitationKeepsTheOriginal() {
        #expect(clean("Um.") == "Um.")
    }

    @Test func unknownSourceOnlyDropsSafeSounds() {
        #expect(clean("Hmm, um tag", "auto") == "Um tag")
    }

    @MainActor @Test func thePromptsAskForCleanSpeechButKeepFeeling() {
        let p = TranslationService.fixingPrompt("Hi", from: "English", target: "fr", ctx: .init(topic: nil, words: [], recent: []), names: [])
        #expect(p.contains("hesitation sounds"))
        #expect(p.contains("\"not\""))
        #expect(p.contains("sarcasm"))
    }
}
