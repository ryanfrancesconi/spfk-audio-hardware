// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio
import Foundation
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAudioHardware

extension HardwareSuite {
    /// Property-change delivery through the pool and the manager, driven by `MockAudioBackend`
    /// firing its recorded listeners. Nested in ``HardwareSuite`` because the backend swap is
    /// process-global.
    @Suite(.serialized, .tags(.hardware, .notification))
    final class PropertyListenerMockTests {
        /// No real device carries this ID, so the shared pool cannot hand back a real device for it.
        static let mockID: AudioObjectID = 900_001

        // MARK: - Listener lifetime and handler access

        /// Fires from a thread while the pool stops and restarts its listeners. The read of the
        /// handler on the firing thread and its reset on the pool's actor race; run under Thread
        /// Sanitizer to see it.
        @Test func firingWhileListenersRestart() async throws {
            try await withPooledMockDevice { device, mock in
                let pool = AudioObjectPool.shared
                let id = device.objectID

                let firing = Task {
                    await runOnThread {
                        for _ in 0 ..< 1000 {
                            mock.fire(objectID: id, addresses: [Self.volumeAddress(element: 0)])
                        }
                    }
                }

                for _ in 0 ..< 1000 {
                    await pool.stopListening()
                    await pool.startListening(to: device)
                }

                await firing.value
            }
        }

        /// A callback already in flight when its listener is stopped and released. Reads freed
        /// memory unless the callback holds what it reaches; run under Address Sanitizer to see it.
        @Test func callbackAfterListenerReleasedPostsNothing() async throws {
            try await withPooledMockDevice { device, mock in
                let id = device.objectID
                let record = try #require(mock.listeners(for: id).first)

                await AudioObjectPool.shared.remove(id)
                #expect(mock.listeners(for: id).isEmpty)

                let recorder = Self.volumeChannelRecorder(objectID: id)

                mock.fireUnconditionally(record, addresses: [Self.volumeAddress(element: 1)])

                try await Task.sleep(for: .milliseconds(300))
                #expect(recorder.recorded.isEmpty)
            }
        }

        // MARK: - Ordering

        /// Changes fired in sequence on one thread reach observers in the same sequence.
        @Test func deviceNotificationsKeepFiringOrder() async throws {
            let count = 500
            var inversionsPerRun = [Int]()

            try await withPooledMockDevice { device, mock in
                let id = device.objectID
                let recorder = Self.volumeChannelRecorder(objectID: id)

                for _ in 0 ..< 20 {
                    recorder.removeAll()

                    await runOnThread {
                        for element in 1 ... UInt32(count) {
                            mock.fire(objectID: id, addresses: [Self.volumeAddress(element: element)])
                        }
                    }

                    let channels = try await recorder.wait(forCount: count, timeout: 5)
                    #expect(channels.count == count)

                    inversionsPerRun.append(Self.inversions(in: channels))
                }
            }

            Log.debug("device inversions per run:", inversionsPerRun)
            #expect(inversionsPerRun.allSatisfy { $0 == 0 }, "inversions per run: \(inversionsPerRun)")
        }

        /// Default-device changes fired in a fixed pattern reach observers in that pattern.
        @Test func hardwareNotificationsKeepFiringOrder() async throws {
            let selectors = [
                kAudioHardwarePropertyDefaultInputDevice,
                kAudioHardwarePropertyDefaultOutputDevice,
                kAudioHardwarePropertyDefaultSystemOutputDevice,
            ]
            let count = 300
            let expected = (0 ..< count).map { $0 % selectors.count }
            var mismatchesPerRun = [Int]()

            try await withPooledMockDevice { device, mock in
                let systemID = AudioObjectID(kAudioObjectSystemObject)
                mock.registerArray(objectID: systemID, selector: kAudioHardwarePropertyDevices, values: [device.objectID])

                let manager = AudioHardwareManager.shared
                try await manager.start()

                let recorder = NotificationRecorder<Int>(
                    names: [.defaultInputDeviceChanged, .defaultOutputDeviceChanged, .defaultSystemOutputDeviceChanged]
                ) { object in
                    switch object as? AudioHardwareNotification {
                    case .defaultInputDeviceChanged: 0
                    case .defaultOutputDeviceChanged: 1
                    case .defaultSystemOutputDeviceChanged: 2
                    default: nil
                    }
                }

                for _ in 0 ..< 20 {
                    recorder.removeAll()

                    await runOnThread {
                        for index in expected {
                            let address = AudioObjectPropertyAddress(
                                mSelector: selectors[index],
                                mScope: kAudioObjectPropertyScopeGlobal,
                                mElement: kAudioObjectPropertyElementMain
                            )
                            mock.fire(objectID: systemID, addresses: [address])
                        }
                    }

                    let received = try await recorder.wait(forCount: count, timeout: 5)
                    #expect(received.count == count)

                    mismatchesPerRun.append(zip(received, expected).filter { $0 != $1 }.count)
                }

                try await manager.unregister()
            }

            Log.debug("hardware mismatches per run:", mismatchesPerRun)
            #expect(mismatchesPerRun.allSatisfy { $0 == 0 }, "mismatches per run: \(mismatchesPerRun)")
        }

        /// `stop()` returns once everything received before it has been posted, and nothing is
        /// posted after it.
        @Test func managerStopDeliversWhatItReceived() async throws {
            let count = 300

            try await withPooledMockDevice { device, mock in
                let systemID = AudioObjectID(kAudioObjectSystemObject)
                mock.registerArray(objectID: systemID, selector: kAudioHardwarePropertyDevices, values: [device.objectID])

                let manager = AudioHardwareManager.shared
                try await manager.start()

                let record = try #require(mock.listeners(for: systemID).first)
                let recorder = NotificationRecorder<AudioObjectID>(names: [.defaultOutputDeviceChanged]) { object in
                    guard case let .defaultOutputDeviceChanged(objectID) = object as? AudioHardwareNotification else { return nil }
                    return objectID
                }

                let address = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )

                await runOnThread {
                    for _ in 0 ..< count {
                        mock.fire(objectID: systemID, addresses: [address])
                    }
                }

                try await manager.stop()
                #expect(recorder.recorded.count == count)

                mock.fireUnconditionally(record, addresses: [address])
                try await Task.sleep(for: .milliseconds(300))
                #expect(recorder.recorded.count == count)

                try await manager.unregister()
            }
        }

        // MARK: - Device name

        /// A rename reported by the HAL is what `name` returns afterwards.
        @Test func nameFollowsRename() async throws {
            try await withPooledMockDevice(name: "Before Rename") { device, mock in
                let id = device.objectID
                #expect(device.name == "Before Rename")

                let recorder = NotificationRecorder<AudioObjectID>(names: [.deviceNameDidChange]) { object in
                    guard case let .deviceNameDidChange(objectID) = object as? AudioDeviceNotification,
                          objectID == id else { return nil }
                    return objectID
                }

                mock.registerString(objectID: id, selector: kAudioObjectPropertyName, value: "After Rename")
                mock.fire(objectID: id, addresses: [
                    AudioObjectPropertyAddress(
                        mSelector: kAudioObjectPropertyName,
                        mScope: kAudioObjectPropertyScopeGlobal,
                        mElement: kAudioObjectPropertyElementMain
                    ),
                ])

                let received = try await recorder.wait(forCount: 1, timeout: 2)
                #expect(received == [id])

                #expect(device.name == "After Rename")
                #expect(device.nameAndID == "After Rename (\(id))")
            }
        }

        // MARK: - Removal

        /// A removed device takes its own streams and their listeners with it, and no other device's.
        @Test func removingADeviceRemovesItsStreams() async throws {
            try await withPooledMockDevice { device, mock in
                let pool = AudioObjectPool.shared
                let ownStreamID: AudioObjectID = 900_011
                let otherStreamID: AudioObjectID = 900_012

                for (streamID, owner) in [(ownStreamID, device.objectID), (otherStreamID, 900_002)] {
                    mock.register(objectID: streamID, selector: kAudioObjectPropertyClass, value: kAudioStreamClassID)
                    mock.register(objectID: streamID, selector: kAudioObjectPropertyOwner, value: owner)
                    let _: AudioStream = try await pool.lookup(id: streamID)
                }

                await pool.startListening()
                #expect(mock.listeners(for: ownStreamID).count == 1)

                await pool.remove(device.objectID)

                let ownStream: AudioStream? = await pool.get(ownStreamID)
                let otherStream: AudioStream? = await pool.get(otherStreamID)
                #expect(ownStream == nil)
                #expect(mock.listeners(for: ownStreamID).isEmpty)
                #expect(otherStream != nil)
                #expect(mock.listeners(for: otherStreamID).count == 1)
            }
        }

        // MARK: - Pool identity

        /// Lookups of one ID that overlap all return the pooled instance, the one the listener updates.
        @Test func concurrentLookupsShareOneInstance() async throws {
            let pool = AudioObjectPool.shared
            await pool.removeAll()

            defer {
                AudioBackend._reset()
            }

            _ = try await MockDeviceFactory.makeDevice(objectID: Self.mockID)

            // The overlap depends on scheduling, so one round alone rarely shows it.
            for _ in 0 ..< 20 {
                let devices = try await withThrowingTaskGroup(of: AudioDevice.self) { group in
                    for _ in 0 ..< 8 {
                        group.addTask { try await pool.lookup(id: Self.mockID) }
                    }
                    return try await group.reduce(into: [AudioDevice]()) { $0.append($1) }
                }

                let pooled: AudioDevice? = await pool.get(Self.mockID)
                await pool.removeAll()

                let instance = try #require(pooled)
                #expect(devices.allSatisfy { $0 === instance })
            }
        }
    }
}

// MARK: - Helpers

extension HardwareSuite.PropertyListenerMockTests {
    /// Pools a mock device, starts listening to it, runs `body`, and leaves the pool empty and the
    /// real backend installed, whether `body` passes or throws.
    func withPooledMockDevice(
        name: String = "Mock Device",
        _ body: (AudioDevice, MockAudioBackend) async throws -> Void
    ) async throws {
        let pool = AudioObjectPool.shared
        await pool.removeAll()

        defer {
            AudioBackend._reset()
        }

        let (device, mock) = try await MockDeviceFactory.makeDevice(objectID: Self.mockID, name: name)

        await pool.insert(device, for: device.objectID)
        await pool.startListening(to: device)

        do {
            try await body(device, mock)
        } catch {
            await pool.removeAll()
            throw error
        }

        await pool.removeAll()
    }

    static func volumeAddress(element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
    }

    /// Records the channel of each volume change posted for `objectID`, except channel 0, which
    /// ``firingWhileListenersRestart()`` fires and the pool may still be posting.
    static func volumeChannelRecorder(objectID: AudioObjectID) -> NotificationRecorder<UInt32> {
        NotificationRecorder(names: [.deviceVolumeDidChange]) { object in
            guard case let .deviceVolumeDidChange(id, channel, _) = object as? AudioDeviceNotification,
                  id == objectID, channel != 0 else { return nil }
            return channel
        }
    }

    /// The number of positions holding a value lower than the one before.
    static func inversions(in values: [UInt32]) -> Int {
        zip(values, values.dropFirst()).filter { $1 < $0 }.count
    }
}
