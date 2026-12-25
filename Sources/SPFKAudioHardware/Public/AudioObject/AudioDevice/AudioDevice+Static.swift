// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware
// Based on SimplyCoreAudio by Ruben Nine (c) 2014-2024. Revision History at https://github.com/rnine/SimplyCoreAudio

import CoreAudio.AudioHardware
import Foundation
import SPFKBase

extension AudioDevice {
    /// Returns the system default audio device for the given selector type.
    ///
    /// - Parameter deviceType: The default device selector (input, output, or alert output).
    /// - Returns: The default `AudioDevice`, or `nil` if none is available.
    public static func defaultDevice(of deviceType: DefaultSelectorType) async -> AudioDevice? {
        let address = AudioObjectPropertyAddress(selector: deviceType.propertySelector)
        var deviceID = AudioDeviceID()

        let status = AudioDevice.getPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                 address: address,
                                                 andValue: &deviceID)

        return await noErr == status ? try? AudioObjectPool.shared.lookup(id: deviceID) : nil
    }

    /// Returns an `AudioDevice` by providing a valid audio device unique identifier.
    ///
    /// - Parameter uid: An audio device unique identifier.
    ///
    /// - Note: If unique identifier is not valid, `nil` will be returned.
    public static func lookup(uid: String) async throws -> AudioDevice {
        let (status, deviceID) = AudioDeviceReference.translate(uid: uid)

        guard noErr == status else {
            throw NSError(description: "lookup failed with error (\(status.fourCC))")
        }

        guard deviceID != kAudioObjectUnknown else {
            throw NSError(description: "lookup failed to find deviceID \(uid). kAudioObjectUnknown (\(kAudioObjectUnknown.fourCC))")
        }

        return try await AudioObjectPool.shared.lookup(id: deviceID)
    }
}
