// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio
import Foundation
import SPFKAudioHardware
import Testing

/// The output device tests play on, which is the same whatever the Mac's output is.
public enum TestOutputDevice {
    /// Apple's sample driver, which is silent. This package's `Tests/Extras` holds a build of it.
    public static let nullDeviceUID = "NullAudioDevice_UID"

    public static let nullDeviceSampleRate: Double = 48000

    private static let minimumSampleRate: Double = 44100

    /// The Null Audio Device, set to ``nullDeviceSampleRate``. Without its driver, a built-in output, the
    /// speakers first, or else the Mac's output, each at its own rate.
    ///
    /// Cancels the current test when none runs at 44.1 kHz or more.
    public static func uid() async throws -> String {
        if let device = try? await AudioDevice.lookup(uid: nullDeviceUID) {
            if device.nominalSampleRate != nullDeviceSampleRate {
                try await device.sampleRateUpdater.updateAndWait(sampleRate: nullDeviceSampleRate)
            }
            return nullDeviceUID
        }

        var candidates = try await AudioHardwareManager.shared.outputDevices()
            .filter { $0.transportType == .builtIn }
            .sorted { first, _ in first.uid == "BuiltInSpeakerDevice" }

        if let device = await AudioDevice.defaultDevice(of: .defaultOutput) { candidates.append(device) }

        for device in candidates {
            if let uid = device.uid, let rate = device.nominalSampleRate, rate >= minimumSampleRate { return uid }
        }

        let rejected = candidates.map { "\($0.name) at \(Int($0.nominalSampleRate ?? 0)) Hz" }
        try Test.cancel(
            "Needs the Null Audio Device, which is not installed, or an output at 44.1 kHz or more. Found: \(rejected)"
        )
    }

    /// The Mac's own output, the speakers first: a second device, whose rate is independent of the Null Audio
    /// Device's. It can be heard, and it can be the Mac's output. Put back whatever a test changes on it.
    ///
    /// Cancels the current test on a Mac without one.
    public static func builtIn() async throws -> AudioDevice {
        let devices = try await AudioHardwareManager.shared.outputDevices().filter { $0.transportType == .builtIn }

        guard let device = devices.first(where: { $0.uid == "BuiltInSpeakerDevice" }) ?? devices.first else {
            try Test.cancel("Needs a built-in output")
        }

        return device
    }

    /// A device only this process sees, on the Null Audio Device, with two inputs and two outputs per stereo
    /// pair. It takes and sets that device's rate. Destroy it with `AudioHardwareDestroyAggregateDevice`.
    ///
    /// Cancels the current test when the driver is not installed.
    public static func makePrivateDevice(
        uid: String = "SPFKTest-\(UUID().uuidString)", stereoPairs: Int = 1
    ) async throws -> AudioDevice {
        guard try await self.uid() == nullDeviceUID else { try Test.cancel("Needs the Null Audio Device") }

        let subDevices = Array(repeating: [kAudioSubDeviceUIDKey: nullDeviceUID], count: stereoPairs)
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SPFK Test",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceMainSubDeviceKey: nullDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
        ]

        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        try #require(status == noErr)

        // It is listed a moment after it is made.
        let deadline = ContinuousClock.now + .seconds(5)
        while AudioDeviceReference(uid: uid) == nil {
            try #require(ContinuousClock.now < deadline, "The private device was never listed")
            try await Task.sleep(for: .milliseconds(10))
        }

        return try await AudioDevice.lookup(id: id)
    }
}
