import AppKit
import Carbon.HIToolbox
import CoreAudio
import Foundation
import Testing
@testable import Cicada

@MainActor @Suite struct BubbleTests {
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func sizesCycleAndStep() {
        #expect(BubbleSize.mini.next == .normal && BubbleSize.normal.next == .large && BubbleSize.large.next == .mini)
        #expect(BubbleSize.large.smaller == .normal && BubbleSize.normal.smaller == .mini && BubbleSize.mini.smaller == nil)
        #expect(BubbleSize.mini.larger == .normal && BubbleSize.normal.larger == .large && BubbleSize.large.larger == nil)
        // Double-click: Normal ⇄ Large.
        #expect(BubbleSize.normal.toggled == .large && BubbleSize.large.toggled == .normal && BubbleSize.mini.toggled == .normal)
    }

    @Test func eachSizeHasItsLimits() {
        #expect(BubbleSize.mini.limits(screen: screen).min == NSSize(width: 300, height: 44))
        #expect(BubbleSize.mini.limits(screen: screen).max == NSSize(width: 300, height: 44))
        let large = BubbleSize.large.limits(screen: screen)
        #expect(large.min == NSSize(width: 340, height: 300))
        #expect(large.max.width == 720)
    }

    @Test func switchingKeepsTheTopRightCornerAndTheScreen() {
        let normal = NSRect(x: 1000, y: 600, width: 340, height: 214)
        var f = BubbleFrames(size: .normal, normal: normal, large: nil)
        // Large by default: 480×600 from the same top-right corner, pushed down into the screen.
        let large = f.frame(for: .large, from: normal, screen: screen)
        #expect(large.size == NSSize(width: 480, height: 600))
        #expect(large.maxX == normal.maxX)
        #expect(large.maxY <= screen.maxY && large.minY >= screen.minY)
        // Mini: the pill at the top right of whatever it came from.
        let mini = f.frame(for: .mini, from: normal, screen: screen)
        #expect(mini == NSRect(x: normal.maxX - 300, y: normal.maxY - 44, width: 300, height: 44))
        // Back to Normal: where it was.
        #expect(f.frame(for: .normal, from: mini, screen: screen) == normal)
        // A Large the user dragged is kept, within the limits.
        f.size = .large
        f.record(NSRect(x: 100, y: 100, width: 2000, height: 500))
        let kept = f.frame(for: .large, from: normal, screen: screen)
        #expect(kept.width == 720 && kept.height == 500 && kept.minX == 100)
        // Mini's frame is never remembered as anyone's.
        f.size = .mini
        f.record(NSRect(x: 5, y: 5, width: 300, height: 44))
        #expect(f.normal == normal && f.large?.height == 500)
    }

    @Test func theSizeAndFramesSurviveARelaunch() throws {
        let d = try #require(UserDefaults(suiteName: "bubble-test-\(UUID().uuidString)"))
        #expect(BubbleFrames.load(d) == BubbleFrames())
        let f = BubbleFrames(size: .large, normal: NSRect(x: 1, y: 2, width: 340, height: 214), large: NSRect(x: 3, y: 4, width: 500, height: 640))
        f.save(d)
        #expect(BubbleFrames.load(d) == f)
    }

    @Test func largeFollowsTheNewestLineUnlessScrolledUp() {
        var f = TranscriptFollow()
        let t = Date()
        let r1 = f.newLine(now: t)
        #expect(r1)
        // The new line pushed the end out of sight: not the user.
        f.endVisible(false, now: t + 0.1)
        #expect(!f.showsJump)
        // Out of sight with no new line: the user scrolled up to read.
        f.endVisible(false, now: t + 2)
        #expect(f.showsJump)
        let r2 = f.newLine(now: t + 3)
        #expect(!r2)
        // Back at the end by hand, or the chip.
        f.endVisible(true, now: t + 4)
        #expect(!f.showsJump && f.newLine(now: t + 5))
        f.endVisible(false, now: t + 9)
        f.jump(now: t + 10)
        #expect(!f.showsJump && f.newLine(now: t + 11))
    }

    @Test func theShortcutIsntMinimiseAll() {
        #expect(AppModel.bubbleShortcut.keyCode == kVK_ANSI_M)
        #expect(AppModel.bubbleShortcut.modifiers == controlKey | optionKey)
        #expect(AppModel.bubbleShortcut.modifiers & cmdKey == 0)
        #expect(AppModel.bubbleShortcut != Shortcut.defaultToggle)
    }

    @Test func theVoiceGoesToSnartsOwnVirtualMic() {
        func d(_ name: String, _ uid: String) -> OutputDevice { OutputDevice(id: AudioObjectID(uid.count), uid: uid, name: name) }
        let b16 = d("BlackHole 16ch", "BlackHole16ch_UID"), b64 = d("BlackHole 64ch", "BlackHole64ch_UID")
        let b2 = d("BlackHole 2ch", "BlackHole2ch_UID"), speakers = d("MacBook Pro Speakers", "BuiltInSpeakerDevice")
        let loop = d("Loopback Audio", "com.rogueamoeba.Loopback:1")
        let channels: (OutputDevice) -> Int = { $0 == b16 ? 16 : $0 == b64 ? 64 : 2 }
        #expect(AudioDevices.preferredVirtual([speakers, b16, b64, b2], channels: channels) == b2)
        #expect(AudioDevices.preferredVirtual([b16, loop], channels: channels) == loop)
        #expect(AudioDevices.preferredVirtual([speakers, b64, b16], channels: channels) == b64)
        #expect(AudioDevices.preferredVirtual([speakers], channels: channels) == nil)
    }
}
