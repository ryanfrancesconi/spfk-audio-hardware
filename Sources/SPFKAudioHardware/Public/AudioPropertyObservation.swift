// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio.AudioHardware
import SPFKBase

/// A direct observation of a Core Audio property. It ends when cancelled or released.
public final class AudioPropertyObservation: Sendable {
    private let listener: AudioObjectPropertyListener

    init(listener: AudioObjectPropertyListener) throws {
        self.listener = listener
        try listener.start()
    }

    /// Ends the observation. The handler is not called again once this returns.
    ///
    /// Waits for a call in progress, so the handler itself must not cancel or release the observation,
    /// or wait on the thread that does.
    public func cancel() {
        do {
            try listener.stop()
        } catch {
            Log.error(error)
        }
    }

    deinit {
        cancel()
    }
}

extension AudioHardwareManager {
    /// Calls `handler` on Core Audio's own thread each time the default output device changes.
    ///
    /// For a response that cannot wait for the main actor or for a device-list update, which
    /// `.defaultOutputDeviceChanged` does. It does not need `start()`, and has no set order relative
    /// to the notification. The handler should return quickly and hand slow work to another thread.
    public nonisolated func observeDefaultOutputDevice(
        _ handler: @escaping @Sendable () -> Void
    ) throws -> AudioPropertyObservation {
        try AudioPropertyObservation(
            listener: AudioObjectPropertyListener(
                notificationType: AudioHardwareNotification.self,
                objectID: AudioObjectID(kAudioObjectSystemObject),
                address: AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDefaultOutputDevice),
                eventHandler: { _ in handler() }
            )
        )
    }
}
