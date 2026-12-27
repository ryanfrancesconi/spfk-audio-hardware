// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio
import Foundation

/// A device known only by its ID, for a caller that cannot suspend for an ``AudioDevice``.
///
/// Every read is a synchronous HAL call that takes no lock and logs nothing, so it can be made from a
/// Core Audio listener. The ID is not checked: reads of a device that is gone fail.
public struct AudioDeviceReference: AudioObjectModel {
    public let objectID: AudioObjectID

    public init(objectID: AudioObjectID) {
        self.objectID = objectID
    }

    /// Nil when no connected device has `uid`.
    public init?(uid: String) {
        let (status, id) = Self.translate(uid: uid)
        guard noErr == status, id != kAudioObjectUnknown else { return nil }

        self.init(objectID: id)
    }

    /// The Mac's output device.
    public static var defaultOutput: AudioDeviceReference? {
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = getPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            address: AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDefaultOutputDevice),
            andValue: &id
        )

        guard noErr == status, id != kAudioObjectUnknown else { return nil }

        return AudioDeviceReference(objectID: id)
    }

    /// The ID is `kAudioObjectUnknown` when the read succeeds and no device has `uid`.
    static func translate(uid: String) -> (status: OSStatus, id: AudioObjectID) {
        var address = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)

        let status = withUnsafePointer(to: &uid) { qualifier in
            AudioBackend.current.getPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                address: &address,
                qualifierDataSize: UInt32(MemoryLayout<CFString>.size),
                qualifierData: qualifier,
                dataSize: &size,
                data: &id
            )
        }

        return (status, id)
    }
}

// MARK: - Properties

extension AudioDeviceReference {
    /// Whether the device runs IO in this process. IO in another process does not count.
    /// Nil when the read fails.
    public var isRunning: Bool? {
        guard let address = validAddress(selector: kAudioDevicePropertyDeviceIsRunning) else { return nil }

        var value = UInt32(0)
        return noErr == getPropertyData(address, andValue: &value) ? value != 0 : nil
    }

    /// False once the device is gone. Nil when the read fails, which it also does for a device that is gone.
    public var isAlive: Bool? {
        guard let address = validAddress(selector: kAudioDevicePropertyDeviceIsAlive) else { return nil }

        var value = UInt32(0)
        return noErr == getPropertyData(address, andValue: &value) ? value != 0 : nil
    }

    /// The rate the device is set to. Nil when the read fails.
    public var nominalSampleRate: Float64? {
        guard let address = validAddress(selector: kAudioDevicePropertyNominalSampleRate) else { return nil }

        var rate = Float64(0)
        return noErr == getPropertyData(address, andValue: &rate) ? rate : nil
    }

    /// The clock the device runs on, 0 when unknown. Devices with the same nonzero domain do not drift
    /// apart. Nil when the read fails.
    public var clockDomain: UInt32? {
        guard let address = validAddress(selector: kAudioDevicePropertyClockDomain) else { return nil }

        var value = UInt32(0)
        return noErr == getPropertyData(address, andValue: &value) ? value : nil
    }

    /// The device's own count of frames and the host time that goes with it, both as of now. Two reads far
    /// enough apart give the rate the device really runs at. Nil while the device is not running.
    ///
    /// The count starts over when the device stops or changes its rate, and is meaningless until the first
    /// callback after a start.
    public var currentTime: AudioTimeStamp? {
        var time = AudioTimeStamp()
        time.mFlags = .sampleHostTimeValid

        guard noErr == AudioDeviceGetCurrentTime(objectID, &time),
              time.mFlags.contains(.sampleHostTimeValid) else { return nil }

        return time
    }

    /// The process with exclusive use of the device, or `-1` when it is free. Some aggregates report 0.
    public var hogModePID: pid_t? {
        guard let address = validAddress(
            selector: kAudioDevicePropertyHogMode,
            scope: kAudioObjectPropertyScopeWildcard
        ) else { return nil }

        var pid = pid_t()
        return noErr == getPropertyData(address, andValue: &pid) ? pid : nil
    }

    /// The devices an aggregate is running on. Empty for any other device.
    public var activeSubDevices: [AudioDeviceReference] {
        guard let address = validAddress(selector: kAudioAggregateDevicePropertyActiveSubDeviceList) else { return [] }

        var ids = [AudioObjectID]()
        guard noErr == getPropertyDataArray(address, value: &ids, andDefaultValue: kAudioObjectUnknown) else { return [] }

        return ids.filter { $0 != kAudioObjectUnknown }.map { AudioDeviceReference(objectID: $0) }
    }

    /// The device another process has exclusive use of: this one, or for an aggregate, which has no hog
    /// mode of its own, one of its members. Nil when IO can start here.
    public var heldByAnotherProcess: AudioDeviceReference? {
        ([self] + activeSubDevices).first { $0.hogModePID.map(Self.isAnotherProcess) ?? false }
    }

    /// A free device reports -1, and some aggregates report 0.
    static func isAnotherProcess(_ hogModePID: pid_t) -> Bool {
        hogModePID > 0 && hogModePID != getpid()
    }

    /// The channel numbers, counted from 1, that the device plays or records stereo on.
    public func preferredChannelsForStereo(scope: Scope) -> StereoPair? {
        guard let address = validAddress(
            selector: kAudioDevicePropertyPreferredChannelsForStereo,
            scope: scope.propertyScope
        ) else { return nil }

        var preferredChannels = [UInt32]()
        let status = getPropertyDataArray(address, value: &preferredChannels, andDefaultValue: 0)

        guard noErr == status, preferredChannels.count == 2 else { return nil }

        return (left: preferredChannels[0], right: preferredChannels[1])
    }

    /// The channels of all the device's streams in `scope`. Nil when the read fails, 0 when it has none.
    public func channelCount(scope: Scope) -> UInt32? {
        guard let address = validAddress(
            selector: kAudioDevicePropertyStreamConfiguration,
            scope: scope.propertyScope
        ) else { return nil }

        var size = UInt32(0)
        guard noErr == getPropertyDataSize(address, andSize: &size) else { return nil }

        // A list with no buffers is shorter than the Swift type.
        let byteCount = max(Int(size), MemoryLayout<AudioBufferList>.size)
        let data = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount, alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { data.deallocate() }
        data.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)

        guard noErr == getPropertyDataBytes(address, size: &size, into: data) else { return nil }

        return UnsafeMutableAudioBufferListPointer(data.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + $1.mNumberChannels }
    }
}
