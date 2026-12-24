// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware
// Based on SimplyCoreAudio by Ruben Nine (c) 2014-2024. Revision History at https://github.com/rnine/SimplyCoreAudio

import CoreAudio
import Foundation
import os
import SPFKBase

/// Closure type for handling property address change notifications.
typealias PropertyAddressNotificationEventHandler = @Sendable (any PropertyAddressNotification) -> Void

/// Manages a Core Audio property listener for a specific `AudioObjectID`.
///
/// Registers an `AudioObjectPropertyListenerProc` via `AudioObjectAddPropertyListener`, by default
/// with a wildcard address, which receives every property change on the target audio object. Incoming
/// `AudioObjectPropertyAddress` values are mapped to typed `PropertyAddressNotification`
/// instances (e.g., `AudioDeviceNotification`, `AudioStreamNotification`) using the
/// provided `notificationType`, and forwarded to the event handler.
///
/// Used by `AudioHardwareManager` to observe system-level hardware events, by `AudioObjectPool` to
/// observe per-device and per-stream property changes, and by `AudioPropertyObservation`.
final class AudioObjectPropertyListener: Sendable {
    let objectID: AudioObjectID

    let notificationType: any PropertyAddressNotification.Type

    private let address: AudioObjectPropertyAddress

    private let eventHandler: PropertyAddressNotificationEventHandler?

    /// The registry key passed to the HAL as client data; `nil` when not listening.
    private let token = OSAllocatedUnfairLock<UInt?>(initialState: nil)

    var isListening: Bool { token.withLock { $0 != nil } }

    /// Creates a new property listener for the given audio object.
    ///
    /// - Parameters:
    ///   - notificationType: The `PropertyAddressNotification` type used to map raw
    ///     `AudioObjectPropertyAddress` values into typed notifications.
    ///   - objectID: The Core Audio object to observe.
    ///   - address: The property to observe; every property by default.
    ///   - eventHandler: Invoked on the HAL's notification thread with each typed notification.
    init(
        notificationType: (some PropertyAddressNotification).Type,
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress = .wildcard,
        eventHandler: PropertyAddressNotificationEventHandler?
    ) {
        self.notificationType = notificationType
        self.objectID = objectID
        self.address = address
        self.eventHandler = eventHandler
    }

    deinit {
        try? stop()
    }

    /// Registers the property listener with Core Audio.
    ///
    /// - Throws: If `AudioObjectAddPropertyListener` returns an error status.
    func start() throws {
        try token.withLock { current in
            guard current == nil else { return }

            let receiver = Receiver(notificationType: notificationType, objectID: objectID, eventHandler: eventHandler)
            let token = ListenerRegistry.insert(receiver)

            var address = address
            let status = AudioBackend.current.addPropertyListener(
                objectID, address: &address, listener: propertyListenerProc, clientData: Self.clientData(for: token)
            )

            guard kAudioHardwareNoError == status else {
                ListenerRegistry.remove(token)
                throw NSError(description: "failed to start listening for (\(notificationType)) with error (\(status.fourCC))")
            }

            current = token
        }
    }

    /// Stops delivery, then removes the listener from Core Audio.
    ///
    /// No notification is delivered once this returns, including from a callback already running.
    ///
    /// `kAudioHardwareBadObjectError` counts as success: a listener cannot outlive its object, and a
    /// device removal is only ever learned after the HAL has destroyed it - absence from
    /// `kAudioHardwarePropertyDevices` is the notification - so this is the ordinary path for a
    /// device that goes away, not a failure.
    ///
    /// - Throws: If `AudioObjectRemovePropertyListener` fails for any other reason. `isListening`
    ///   stays `true` in that case, so a caller may retry.
    func stop() throws {
        try token.withLock { current in
            guard let token = current else { return }

            ListenerRegistry.remove(token)

            var address = address

            switch AudioBackend.current.removePropertyListener(
                objectID, address: &address, listener: propertyListenerProc, clientData: Self.clientData(for: token)
            ) {
            case kAudioHardwareNoError,
                 kAudioHardwareBadObjectError:
                current = nil

            case let status:
                throw NSError(description: "failed to stop listening for (\(notificationType)) with error (\(status.fourCC))")
            }
        }
    }

    private static func clientData(for token: UInt) -> UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: token)
    }
}

// MARK: - Delivery

extension AudioObjectPropertyListener {
    /// Maps the HAL's addresses to typed notifications for one listener.
    final class Receiver: Sendable {
        let objectID: AudioObjectID
        let notificationType: any PropertyAddressNotification.Type
        let eventHandler: PropertyAddressNotificationEventHandler?

        /// Whether delivery is still allowed. Held while the handler runs, by this receiver alone.
        private let isActive = OSAllocatedUnfairLock(initialState: true)

        init(
            notificationType: any PropertyAddressNotification.Type,
            objectID: AudioObjectID,
            eventHandler: PropertyAddressNotificationEventHandler?
        ) {
            self.notificationType = notificationType
            self.objectID = objectID
            self.eventHandler = eventHandler
        }

        /// Unrecognized addresses are ignored.
        func receive(_ addresses: [AudioObjectPropertyAddress]) {
            guard let eventHandler else { return }

            isActive.withLock { isActive in
                guard isActive else { return }

                for address in addresses {
                    guard let notification = notificationType.init(objectID: objectID, propertyAddress: address) else {
                        continue
                    }

                    eventHandler(notification)
                }
            }
        }

        /// Returns after any delivery in progress has finished; none starts afterwards.
        func deactivate() {
            isActive.withLock { $0 = false }
        }
    }

    /// The listening receivers, keyed by the token the HAL hands back as client data.
    ///
    /// The HAL holds a number rather than a pointer, so a callback arriving after removal finds no
    /// entry instead of freed memory.
    enum ListenerRegistry {
        private struct State {
            var nextToken: UInt = 1
            var receivers = [UInt: Receiver]()
        }

        private static let state = OSAllocatedUnfairLock(initialState: State())

        static func insert(_ receiver: Receiver) -> UInt {
            state.withLock { state in
                let token = state.nextToken
                state.nextToken += 1
                state.receivers[token] = receiver
                return token
            }
        }

        /// Returns after any delivery to this token in progress has finished.
        static func remove(_ token: UInt) {
            let receiver = state.withLock { $0.receivers.removeValue(forKey: token) }
            receiver?.deactivate()
        }

        /// Delivers under the receiver's own lock, so a slow handler holds up no other listener.
        static func deliver(_ addresses: [AudioObjectPropertyAddress], to token: UInt) {
            let receiver = state.withLock { $0.receivers[token] }
            receiver?.receive(addresses)
        }
    }
}

/// The `@convention(c)` callback passed to `AudioObjectAddPropertyListener`.
///
/// Core Audio invokes it on its own thread with the token registered as client data.
private func propertyListenerProc(
    objectID _: UInt32,
    numInAddresses: UInt32,
    inAddresses: UnsafePointer<AudioObjectPropertyAddress>,
    clientData: UnsafeMutableRawPointer?
) -> OSStatus {
    let addresses = Array(UnsafeBufferPointer(start: inAddresses, count: Int(numInAddresses)))

    AudioObjectPropertyListener.ListenerRegistry.deliver(addresses, to: UInt(bitPattern: clientData))

    return kAudioHardwareNoError
}
