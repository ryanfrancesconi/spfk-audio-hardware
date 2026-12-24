// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware
// Based on SimplyCoreAudio by Ruben Nine (c) 2014-2024. Revision History at https://github.com/rnine/SimplyCoreAudio

import CoreAudio
import Foundation
import SPFKBase

/// Manages asynchronous sample rate changes for an `AudioDevice`.
///
/// When a sample rate change is requested via `updateAndWait(sampleRate:)`, this actor
/// sets the nominal sample rate on the device and then waits for Core Audio to confirm
/// the change via a `deviceNominalSampleRateDidChange` notification before returning.
public actor SampleRateState {
    var updateTask: Task<Float64?, Error>?

    /// How long to wait for Core Audio's notification, in seconds.
    var timeout: TimeInterval = 2

    /// The `AudioObjectID` of the device this state is associated with.
    public var objectID: AudioObjectID?

    /// Associates this state with a specific audio device.
    ///
    /// Called during `AudioDevice` initialization to bind the state to its device.
    ///
    /// - Parameter objectID: The device's `AudioObjectID`.
    public func update(objectID: AudioObjectID) {
        self.objectID = objectID
    }

    func update(timeout: TimeInterval) {
        self.timeout = timeout
    }

    /// Update the device sample rate and wait for the completion.
    /// Errors will be thrown if the sample rate requested isn't compatible.
    /// - Parameter sampleRate: Sample rate to set.
    public func updateAndWait(sampleRate requestedRate: Double) async throws {
        updateTask?.cancel()

        guard let objectID else {
            throw NSError(description: "device hasn't been set")
        }

        let device = try await AudioDevice.lookup(id: objectID)

        guard let nominalSampleRate = device.nominalSampleRate else {
            throw NSError(description: "nominalSampleRate is nil")
        }

        let nameAndID = device.nameAndID

        guard requestedRate != nominalSampleRate else {
            Log.error("\(nameAndID) is already set to \(requestedRate). Ignoring this call.")
            return
        }

        let benchmark = Benchmark(label: "\((#file as NSString).lastPathComponent):\(#function) sampleRate(\(requestedRate))"); defer { benchmark.stop() }

        guard let nominalSampleRates = device.nominalSampleRates,
              nominalSampleRates.contains(requestedRate)
        else {
            throw NSError(description: "\(nameAndID) doesn't support \(requestedRate) Hz")
        }

        // Observing before the rate is set, so a notification that arrives at once is not missed.
        let (rateChanges, continuation) = AsyncStream.makeStream(of: Void.self)
        let observer = NotificationCenter.default.addObserver(
            forName: .deviceNominalSampleRateDidChange, object: nil, queue: nil
        ) { notification in
            // Any device may post this notification.
            guard case let .deviceNominalSampleRateDidChange(notifiedID) = notification.object as? AudioDeviceNotification,
                  notifiedID == objectID
            else { return }

            continuation.yield()
        }

        defer {
            NotificationCenter.default.removeObserver(observer)
            continuation.finish()
        }

        let task = Task<Float64?, Error> { [timeout] in
            try await withThrowingTaskGroup(of: Float64?.self, returning: Float64?.self) { group in
                group.addTask {
                    for await _ in rateChanges {
                        // A late notification for an earlier change still reads the old rate.
                        guard device.nominalSampleRate == requestedRate else { continue }

                        return requestedRate
                    }

                    return nil
                }

                group.addTask {
                    try await Task.sleep(seconds: timeout)

                    // The device may have changed without posting.
                    return device.nominalSampleRate
                }

                let result = try await group.next()
                group.cancelAll()

                return result ?? nil
            }
        }
        updateTask = task

        guard !task.isCancelled else {
            throw CancellationError()
        }

        let status = device.setNominalSampleRate(requestedRate)

        guard kAudioHardwareNoError == status else {
            throw NSError(description: "(kAudioDevicePropertyNominalSampleRate) Action failed to update \(nameAndID)'s sample rate to \(requestedRate) with error \(status.fourCC).")
        }

        let result = await task.result

        switch result {
        case let .success(newSampleRate):
            guard let newSampleRate, requestedRate == newSampleRate else {
                let actualRate = device.nominalSampleRate
                throw NSError(description: "Failed to update \(nameAndID)'s sample rate to \(requestedRate). Device is set to \(actualRate?.string ?? newSampleRate?.string ?? "nil").")
            }

        case let .failure(error):
            let actualRate = device.nominalSampleRate
            throw NSError(description: "\(nameAndID) Failed to update to \(requestedRate) Hz (actual: \(actualRate?.string ?? "unknown")). " + error.localizedDescription)
        }

        // OK
        Log.debug("\(nameAndID) has updated to \(requestedRate) Hz.")
        updateTask = nil
    }
}
