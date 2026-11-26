// Copyright 2026 CognivexAI. Apache License 2.0.
import CoreAudio
import Foundation

extension AudioDevices {
    /// The virtual mic Snart installs (`VirtualMicInstaller`, BlackHole 2ch).
    static let ownVirtualMic = "BlackHole 2ch"

    /// Where the voice goes when none is chosen: Snart's own virtual mic, then any two-channel
    /// virtual device, then any other. BlackHole 16ch or 64ch installed for another app comes
    /// last, so the voice never ends up where that app plays it back.
    static func preferredVirtual(_ devices: [OutputDevice], channels: (OutputDevice) -> Int) -> OutputDevice? {
        let virtual = devices.filter(\.isVirtualMic)
        return virtual.first { $0.name.caseInsensitiveCompare(ownVirtualMic) == .orderedSame || $0.uid.hasPrefix("BlackHole2ch") }
            ?? virtual.first { channels($0) == 2 }
            ?? virtual.first
    }

    /// Output channels of a device (0 when unknown).
    static func outputChannels(_ device: OutputDevice) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device.id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device.id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
