// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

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
}
