// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio
import Foundation
import os
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAudioHardware

extension HardwareSuite {
    @Suite(.serialized, .tags(.hardware, .notification), .nullDeviceState)
    final class PropertyListenerHardwareTests: NullDeviceTestCase {
        /// Restarts the manager while the Null device's mute and volume change on another thread,
        /// so the HAL delivers callbacks around listener removal.
        @Test func restartWhileDevicePropertiesChange() async throws {
            let nullDevice = try #require(nullDevice)
            let isDone = OSAllocatedUnfairLock(initialState: false)

            let toggling = Task {
                await runOnThread {
                    var isOn = false

                    while !isDone.withLock({ $0 }) {
                        isOn.toggle()
                        _ = nullDevice.setMute(isOn, channel: 0, scope: .output)
                        _ = nullDevice.setVolume(isOn ? 0.4 : 0.6, channel: 0, scope: .output)
                        usleep(1000)
                    }
                }
            }

            for iteration in 1 ... 1000 {
                try await hardwareManager.unregister()
                try await hardwareManager.start()

                if iteration % 100 == 0 { print("restart iteration", iteration) }
            }

            isDone.withLock { $0 = true }
            await toggling.value
        }

        /// A stopped listener posts nothing for a later change.
        @Test func stoppedListenerPostsNothing() async throws {
            let nullDevice = try #require(nullDevice)
            let id = nullDevice.objectID

            let recorder = NotificationRecorder<AudioObjectID>(names: [.deviceMuteDidChange]) { object in
                guard case let .deviceMuteDidChange(objectID, _, _) = object as? AudioDeviceNotification,
                      objectID == id else { return nil }
                return objectID
            }

            #expect(nullDevice.setMute(true, channel: 0, scope: .output) == kAudioHardwareNoError)
            try await recorder.wait(forCount: 1, timeout: 3)
            #expect(recorder.recorded.isNotEmpty)

            await AudioObjectPool.shared.stopListening()
            recorder.removeAll()

            #expect(nullDevice.setMute(false, channel: 0, scope: .output) == kAudioHardwareNoError)
            try await wait(sec: 0.5)
            #expect(recorder.recorded.isEmpty)
        }

        /// Renames an aggregate over the Null device and expects `name` to follow.
        @Test func aggregateNameFollowsRename() async throws {
            let aggregate = try await createAggregateDevice()

            do {
                try await renameAndCheck(aggregate)
            } catch {
                try await removeAggregateDeviceAndWait(aggregate)
                throw error
            }

            try await removeAggregateDeviceAndWait(aggregate)
        }

        private func renameAndCheck(_ device: AudioDevice) async throws {
            let id = device.objectID
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )

            var isSettable: DarwinBoolean = false
            let settableStatus = AudioBackend.current.isPropertySettable(id, address: &address, isSettable: &isSettable)
            print("aggregate name settable:", isSettable.boolValue, "status:", settableStatus.fourCC)

            guard settableStatus == kAudioHardwareNoError, isSettable.boolValue else { return }

            await AudioObjectPool.shared.startListening(to: device)

            let recorder = NotificationRecorder<AudioObjectID>(names: [.deviceNameDidChange]) { object in
                guard case let .deviceNameDidChange(objectID) = object as? AudioDeviceNotification,
                      objectID == id else { return nil }
                return objectID
            }

            let newName = "\(Self.aggregateDeviceName) Renamed"
            var cfName = newName as CFString

            let status = withUnsafePointer(to: &cfName) { pointer in
                AudioBackend.current.setPropertyData(
                    id,
                    address: &address,
                    qualifierDataSize: 0,
                    qualifierData: nil,
                    dataSize: UInt32(MemoryLayout<CFString>.size),
                    data: pointer
                )
            }
            #expect(status == kAudioHardwareNoError)

            let received = try await recorder.wait(forCount: 1, timeout: 3)
            #expect(received == [id])
            #expect(device.objectName == newName)
            #expect(device.name == newName)
        }
    }
}
