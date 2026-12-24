// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio
import Foundation
import os
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAudioHardware

extension HardwareSuite {
    /// What a direct observation promises over the posted notification, driven by `MockAudioBackend`.
    @Suite(.serialized, .tags(.hardware, .notification))
    final class PropertyObservationMockTests {
        static let systemID = AudioObjectID(kAudioObjectSystemObject)

        /// Real events never carry these IDs.
        static let deviceIDs: [AudioObjectID] = [900_101, 900_102, 900_103]

        static let defaultOutput = AudioObjectPropertyAddress(selector: kAudioHardwarePropertyDefaultOutputDevice)

        // MARK: - Delivery

        /// The change arrives while the device list is still being read and the main actor is held.
        @Test func defaultOutputChangeWaitsForNothing() async throws {
            try await withMockDevices { mock in
                let manager = AudioHardwareManager.shared
                try await manager.start()

                let release = Gate(), listIsReading = Gate(), mainIsHeld = Gate(), received = Gate()

                let observation = try manager.observeDefaultOutputDevice { received.open() }

                mock.setReadHandler { key in
                    guard key.selector == kAudioHardwarePropertyDevices else { return }
                    listIsReading.open()
                    release.wait(seconds: 10)
                }

                await runOnThread {
                    mock.fire(objectID: Self.systemID, addresses: [AudioObjectPropertyAddress(selector: kAudioObjectPropertyOwnedObjects)])
                }
                let isListReading = await waitOnThread(listIsReading)

                let holdingMain = Task { @MainActor in
                    mainIsHeld.open()
                    release.wait(seconds: 10)
                }
                let isMainHeld = await waitOnThread(mainIsHeld)

                await runOnThread {
                    mock.fire(objectID: Self.systemID, addresses: [Self.defaultOutput])
                }
                let wasReceived = received.isOpen

                release.open()
                await holdingMain.value
                mock.setReadHandler(nil)
                observation.cancel()
                try await manager.unregister()

                #expect(isListReading)
                #expect(isMainHeld)
                #expect(wasReceived)
            }
        }

        /// A handler still running for one object leaves the others' events alone.
        @Test func slowHandlerHoldsUpNoOtherListener() async throws {
            try await withMockDevices { mock in
                let release = Gate(), slowIsRunning = Gate(), received = Gate()

                let slow = AudioObjectPropertyListener(
                    notificationType: AudioDeviceNotification.self,
                    objectID: Self.deviceIDs[0],
                    eventHandler: { _ in
                        slowIsRunning.open()
                        release.wait(seconds: 10)
                    }
                )
                try slow.start()
                let observation = try AudioHardwareManager.shared.observeDefaultOutputDevice { received.open() }

                let slowDelivery = Task {
                    await runOnThread {
                        mock.fire(objectID: Self.deviceIDs[0], addresses: [AudioObjectPropertyAddress(selector: kAudioObjectPropertyName)])
                    }
                }
                let isSlowRunning = await waitOnThread(slowIsRunning)

                let otherDelivery = Task {
                    await runOnThread { mock.fire(objectID: Self.systemID, addresses: [Self.defaultOutput]) }
                }
                let wasReceived = await waitOnThread(received, seconds: 3)

                release.open()
                await slowDelivery.value
                await otherDelivery.value
                observation.cancel()
                try slow.stop()

                #expect(isSlowRunning)
                #expect(wasReceived)
            }
        }

        // MARK: - Cancelling

        /// A callback that Core Audio had already begun when the observation ended is not delivered.
        @Test func nothingArrivesAfterCancel() async throws {
            try await withMockDevices { mock in
                let count = OSAllocatedUnfairLock(initialState: 0)
                let observation = try AudioHardwareManager.shared.observeDefaultOutputDevice { count.withLock { $0 += 1 } }
                let record = try #require(mock.listeners(for: Self.systemID).first)

                mock.fireUnconditionally(record, addresses: [Self.defaultOutput])
                observation.cancel()
                mock.fireUnconditionally(record, addresses: [Self.defaultOutput])

                #expect(count.withLock { $0 } == 1)
                #expect(mock.listeners(for: Self.systemID).isEmpty)
            }
        }

        /// `cancel()` returns only once a handler already running has finished.
        @Test func cancelWaitsForARunningHandler() async throws {
            try await withMockDevices { mock in
                let release = Gate(), isRunning = Gate(), cancelReturned = Gate()
                let observation = try AudioHardwareManager.shared.observeDefaultOutputDevice {
                    isRunning.open()
                    release.wait(seconds: 10)
                }

                let delivery = Task {
                    await runOnThread { mock.fire(objectID: Self.systemID, addresses: [Self.defaultOutput]) }
                }
                let wasRunning = await waitOnThread(isRunning)

                let cancelling = Task {
                    await runOnThread {
                        observation.cancel()
                        cancelReturned.open()
                    }
                }

                // The window in which it must not return.
                let returnedEarly = await waitOnThread(cancelReturned, seconds: 0.2)

                release.open()
                await cancelling.value
                await delivery.value

                #expect(wasRunning)
                #expect(!returnedEarly)
            }
        }

        /// Releasing the observation ends it, so an owner that goes away needs no teardown.
        @Test func releaseEndsTheObservation() async throws {
            try await withMockDevices { mock in
                var observation: AudioPropertyObservation? = try AudioHardwareManager.shared.observeDefaultOutputDevice {}
                #expect(observation != nil)
                #expect(mock.listeners(for: Self.systemID).count == 1)

                observation = nil
                #expect(mock.listeners(for: Self.systemID).isEmpty)
            }
        }

        // MARK: - Sample rate

        /// The device posts its rate change before the call that sets the rate has returned.
        @Test func updateAndWaitCatchesAnImmediateNotification() async throws {
            try await withMockDevices { mock in
                let id = Self.deviceIDs[0]
                Self.registerRates(mock, id: id)
                mock.setSetHandler { key in
                    guard key.selector == kAudioDevicePropertyNominalSampleRate else { return }
                    let notification = AudioDeviceNotification.deviceNominalSampleRateDidChange(objectID: id)
                    NotificationCenter.default.post(name: notification.name, object: notification)
                }

                let device: AudioDevice = try await AudioDevice.lookup(id: id)
                let timeout: TimeInterval = 10
                await device.sampleRateUpdater.update(timeout: timeout)

                let start = ContinuousClock.now
                try await device.sampleRateUpdater.updateAndWait(sampleRate: 48000)

                // Finishing only at the timeout means the notification was missed.
                #expect(ContinuousClock.now - start < .seconds(timeout / 2))
                #expect(device.nominalSampleRate == 48000)
            }
        }

        /// The device takes the new rate and never says so.
        @Test func updateAndWaitAcceptsAnUnannouncedChange() async throws {
            try await withMockDevices { mock in
                Self.registerRates(mock, id: Self.deviceIDs[0])

                let device: AudioDevice = try await AudioDevice.lookup(id: Self.deviceIDs[0])
                await device.sampleRateUpdater.update(timeout: 0.1)

                try await device.sampleRateUpdater.updateAndWait(sampleRate: 48000)
                #expect(device.nominalSampleRate == 48000)
            }
        }

        // MARK: - Listing

        /// A model UID costs a Core Audio read, so pairing devices reads each one once.
        @Test func splitDevicesReadsEachModelUIDOnce() async throws {
            try await withMockDevices { mock in
                let reads = OSAllocatedUnfairLock(initialState: 0)
                mock.setReadHandler { key in
                    guard key.selector == kAudioDevicePropertyModelUID else { return }
                    reads.withLock { $0 += 1 }
                }

                _ = try await AudioHardwareManager.shared.splitDevices()

                #expect(reads.withLock { $0 } == Self.deviceIDs.count)
            }
        }
    }
}

// MARK: - Helpers

extension HardwareSuite.PropertyObservationMockTests {
    /// A one-way signal between threads; every wait is bounded.
    final class Gate: Sendable {
        private let isOpened = OSAllocatedUnfairLock(initialState: false)

        var isOpen: Bool { isOpened.withLock { $0 } }

        func open() { isOpened.withLock { $0 = true } }

        @discardableResult
        func wait(seconds: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !isOpen, Date() < deadline { usleep(500) }
            return isOpen
        }
    }

    /// Waits off the cooperative pool, whose threads the test may be holding.
    func waitOnThread(_ gate: Gate, seconds: TimeInterval = 5) async -> Bool {
        await runOnThread { gate.wait(seconds: seconds) }
        return gate.isOpen
    }

    /// Installs a mock whose device list holds ``deviceIDs``, and leaves the pool empty and the real
    /// backend installed.
    func withMockDevices(_ body: (MockAudioBackend) async throws -> Void) async throws {
        let pool = AudioObjectPool.shared
        await pool.removeAll()

        let mock = MockAudioBackend()
        for id in Self.deviceIDs {
            mock.register(objectID: id, selector: kAudioObjectPropertyClass, value: kAudioDeviceClassID)
            mock.registerString(objectID: id, selector: kAudioObjectPropertyName, value: "Mock \(id)")
            mock.registerString(objectID: id, selector: kAudioDevicePropertyModelUID, value: "Model \(id)")
        }
        mock.registerArray(objectID: Self.systemID, selector: kAudioHardwarePropertyDevices, values: Self.deviceIDs)
        AudioBackend._setForTesting(mock)

        defer { AudioBackend._reset() }

        do {
            try await body(mock)
        } catch {
            await pool.removeAll()
            throw error
        }

        await pool.removeAll()
    }

    static func registerRates(_ mock: MockAudioBackend, id: AudioObjectID) {
        mock.register(objectID: id, selector: kAudioDevicePropertyNominalSampleRate, value: Float64(44100), settable: true)
        mock.registerArray(
            objectID: id,
            selector: kAudioDevicePropertyAvailableNominalSampleRates,
            scope: kAudioObjectPropertyScopeWildcard,
            values: [44100, 48000].map { AudioValueRange(mMinimum: $0, mMaximum: $0) }
        )
    }
}
