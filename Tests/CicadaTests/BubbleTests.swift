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
        #expect(BubbleSize.mini.limits(screen: screen).min == BubbleSize.miniSize)
        #expect(BubbleSize.mini.limits(screen: screen).max == BubbleSize.miniSize)
        // Normal can't be dragged into a second Large.
        #expect(BubbleSize.normal.limits(screen: screen).max.height == 360)
        let large = BubbleSize.large.limits(screen: screen)
        #expect(large.min == NSSize(width: 420, height: 440))
        #expect(large.max.width == 720)
    }

    @Test func switchingGrowsFromWhereTheBubbleIsAndNeverJumps() {
        let normal = NSRect(x: 1000, y: 600, width: 340, height: 214)
        var f = BubbleFrames(size: .normal, normal: normal, large: nil)
        // On the right half: Large grows left and down from the same top-right corner, kept on screen.
        let large = f.frame(for: .large, from: normal, screen: screen)
        #expect(large.size == NSSize(width: 480, height: 600))
        #expect(large.maxX == normal.maxX && large.maxY == normal.maxY)
        #expect(large.minY >= screen.minY)
        // Mini: the compact card at the same top-right corner.
        let mini = f.frame(for: .mini, from: normal, screen: screen)
        let m = BubbleSize.miniSize
        #expect(mini == NSRect(x: normal.maxX - m.width, y: normal.maxY - m.height, width: m.width, height: m.height))
        // Back to Normal: its size, at the same corner.
        #expect(f.frame(for: .normal, from: mini, screen: screen) == normal)
        // On the left half the left edge stays put instead.
        let left = NSRect(x: 40, y: 600, width: 340, height: 214)
        let grown = f.frame(for: .large, from: left, screen: screen)
        #expect(grown.minX == 40 && grown.maxY == left.maxY)
        // A Large the user dragged elsewhere keeps its size, not its old place.
        f.size = .large
        f.record(NSRect(x: 100, y: 100, width: 2000, height: 500))
        let kept = f.frame(for: .large, from: normal, screen: screen)
        #expect(kept.width == 720 && kept.height == 500 && kept.maxX == normal.maxX && kept.maxY == normal.maxY)
        // Mini's frame is never remembered as anyone's.
        f.size = .mini
        f.record(NSRect(x: 5, y: 5, width: 340, height: 96))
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
