// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware
// Based on SimplyCoreAudio by Ruben Nine (c) 2014-2024. Revision History at https://github.com/rnine/SimplyCoreAudio

import AVFoundation
import CoreAudio
import Foundation
import Numerics
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAudioHardware

extension HardwareSuite {
    @Suite(.serialized, .tags(.hardware), .nullDeviceState)
    final class NullDeviceTests: NullDeviceTestCase {
        @Test func deviceLookUp() async throws {
            let nullDevice = try #require(nullDevice)
            let deviceUID = try #require(nullDevice.uid)

            let lookupDevice: AudioDevice = try await AudioObjectPool.shared.lookup(id: nullDevice.id)

            #expect(lookupDevice == nullDevice)

            try await #expect(AudioDevice.lookup(uid: deviceUID) == nullDevice)
        }

        @Test(arguments: DefaultSelectorType.allCases)
        func promoteDevice(deviceType: DefaultSelectorType) async throws {
            let nullDevice = try #require(nullDevice)

            print(deviceType)

            let status = try nullDevice.promote(to: deviceType)
            #expect(noErr == status)

            let isDefaultDevice = await nullDevice.isDefaultDevice(for: deviceType)
            #expect(isDefaultDevice)

            try await wait(sec: 1)
        }

        @Test func generalDeviceInformation() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.name == "Null Audio Device")
            #expect(nullDevice.manufacturer == "Apple Inc.")
            #expect(nullDevice.uid == "NullAudioDevice_UID")
            #expect(nullDevice.modelUID == "NullAudioDevice_ModelUID")
            #expect(nullDevice.configurationApplication == "com.apple.audio.AudioMIDISetup")
            #expect(nullDevice.transportType == .virtual)

            let isInputOnlyDevice = await nullDevice.isInputOnlyDevice
            let isOutputOnlyDevice = await nullDevice.isOutputOnlyDevice

            #expect(isInputOnlyDevice == false)
            #expect(isOutputOnlyDevice == false)
            #expect(!nullDevice.isHidden)

            #expect(nullDevice.isJackConnected(scope: .output) == nil)
            #expect(nullDevice.isJackConnected(scope: .input) == nil)

            #expect(nullDevice.isAlive)
            #expect(!nullDevice.isRunning)

            await #expect(nullDevice.physicalChannels(scope: .output) == 2)
            await #expect(nullDevice.physicalChannels(scope: .input) == 2)

            #expect(nullDevice.ownedObjectIDs != nil)
            #expect(nullDevice.controlList != nil)
            await #expect(nullDevice.relatedDevices != nil)
        }

        @Test func lowFrequencyEffects() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.shouldOwniSub == nil)
            nullDevice.shouldOwniSub = true
            #expect(nullDevice.shouldOwniSub == nil)

            #expect(nullDevice.lfeMute == nil)
            nullDevice.lfeMute = true
            #expect(nullDevice.lfeMute == nil)

            #expect(nullDevice.lfeVolume == nil)
            nullDevice.lfeVolume = 1.0
            #expect(nullDevice.lfeVolume == nil)

            #expect(nullDevice.lfeVolumeDecibels == nil)
            nullDevice.lfeVolumeDecibels = 6.0
            #expect(nullDevice.lfeVolumeDecibels == nil)
        }

        @Test func inputOutputLayout() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.layoutChannels(scope: .output) == 2)
            #expect(nullDevice.layoutChannels(scope: .input) == 2)

            await #expect(nullDevice.physicalChannels(scope: .output) == 2)
            await #expect(nullDevice.physicalChannels(scope: .input) == 2)

            let isInputOnlyDevice = await nullDevice.isInputOnlyDevice
            let isOutputOnlyDevice = await nullDevice.isOutputOnlyDevice

            #expect(!isInputOnlyDevice)
            #expect(!isOutputOnlyDevice)
        }

        @Test func volumeInfo() async throws {
            let nullDevice = try #require(nullDevice)
            var volumeInfo: VolumeInfo!

            #expect(kAudioHardwareNoError == nullDevice.setMute(false, channel: 0, scope: .output))

            volumeInfo = nullDevice.volumeInfo(channel: 0, scope: .output)
            #expect(volumeInfo.hasVolume == true)
            #expect(volumeInfo.canSetVolume == true)
            #expect(volumeInfo.canMute == true)
            #expect(volumeInfo.isMuted == false)
            #expect(volumeInfo.canPlayThru == false)
            #expect(volumeInfo.isPlayThruSet == false)

            #expect(kAudioHardwareNoError == nullDevice.setVolume(0, channel: 0, scope: .output))
            volumeInfo = nullDevice.volumeInfo(channel: 0, scope: .output)
            #expect(volumeInfo.volume == 0)

            #expect(kAudioHardwareNoError == nullDevice.setVolume(0.5, channel: 0, scope: .output))
            volumeInfo = nullDevice.volumeInfo(channel: 0, scope: .output)
            #expect(volumeInfo.volume == 0.5)

            #expect(nullDevice.volumeInfo(channel: 1, scope: .output) == nil)
            #expect(nullDevice.volumeInfo(channel: 2, scope: .output) == nil)
            #expect(nullDevice.volumeInfo(channel: 3, scope: .output) == nil)
            #expect(nullDevice.volumeInfo(channel: 4, scope: .output) == nil)

            #expect(nullDevice.volumeInfo(channel: 0, scope: .input) != nil)
            #expect(nullDevice.volumeInfo(channel: 1, scope: .input) == nil)
            #expect(nullDevice.volumeInfo(channel: 2, scope: .input) == nil)
            #expect(nullDevice.volumeInfo(channel: 3, scope: .input) == nil)
            #expect(nullDevice.volumeInfo(channel: 4, scope: .input) == nil)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func volume(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)

            #expect(kAudioHardwareNoError == nullDevice.setVolume(0, channel: 0, scope: scope))
            #expect(nullDevice.volume(channel: 0, scope: scope) == 0)

            #expect(kAudioHardwareNoError == nullDevice.setVolume(0.5, channel: 0, scope: scope))
            #expect(nullDevice.volume(channel: 0, scope: scope) == 0.5)

            #expect(kAudioHardwareNoError != nullDevice.setVolume(0.5, channel: 1, scope: scope))
            #expect(nullDevice.volume(channel: 1, scope: scope) == nil)

            #expect(kAudioHardwareNoError != nullDevice.setVolume(0.5, channel: 2, scope: .output))
            #expect(nullDevice.volume(channel: 2, scope: scope) == nil)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func volumeInDecibels(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.canSetVolume(channel: 0, scope: scope))
            #expect(kAudioHardwareNoError == nullDevice.setVolume(0, channel: 0, scope: scope))
            #expect(nullDevice.volumeInDecibels(channel: 0, scope: scope) == -96)
            #expect(kAudioHardwareNoError == nullDevice.setVolume(0.5, channel: 0, scope: scope))
            #expect(nullDevice.volumeInDecibels(channel: 0, scope: scope) == -70.5)

            #expect(!nullDevice.canSetVolume(channel: 1, scope: scope))
            #expect(kAudioHardwareNoError != nullDevice.setVolume(0.5, channel: 1, scope: scope))
            #expect(nullDevice.volumeInDecibels(channel: 1, scope: scope) == nil)

            #expect(!nullDevice.canSetVolume(channel: 2, scope: scope))
            #expect(kAudioHardwareNoError != nullDevice.setVolume(0.5, channel: 2, scope: scope))
            #expect(nullDevice.volumeInDecibels(channel: 2, scope: scope) == nil)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func mute(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.canMute(channel: 0, scope: scope))
            #expect(kAudioHardwareNoError == nullDevice.setMute(true, channel: 0, scope: scope))
            #expect(nullDevice.isMuted(channel: 0, scope: scope) == true)
            #expect(kAudioHardwareNoError == nullDevice.setMute(false, channel: 0, scope: scope))
            #expect(nullDevice.isMuted(channel: 0, scope: scope) == false)

            #expect(!nullDevice.canMute(channel: 1, scope: scope))
            #expect(kAudioHardwareNoError != nullDevice.setMute(true, channel: 1, scope: scope))
            #expect(nullDevice.isMuted(channel: 1, scope: scope) == nil)

            #expect(!nullDevice.canMute(channel: 2, scope: scope))
            #expect(kAudioHardwareNoError != nullDevice.setMute(true, channel: 2, scope: scope))
            #expect(nullDevice.isMuted(channel: 2, scope: scope) == nil)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func mainChannelMute(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.canMuteMainChannel(scope: scope) == true)
            #expect(kAudioHardwareNoError == nullDevice.setMute(false, channel: 0, scope: scope))
            #expect(nullDevice.isMainChannelMuted(scope: scope) == false)
            #expect(kAudioHardwareNoError == nullDevice.setMute(true, channel: 0, scope: scope))
            #expect(nullDevice.isMainChannelMuted(scope: scope) == true)

            #expect(nullDevice.canMuteMainChannel(scope: scope) == true)
            #expect(kAudioHardwareNoError == nullDevice.setMute(false, channel: 0, scope: scope))
            #expect(nullDevice.isMainChannelMuted(scope: scope) == false)
            #expect(kAudioHardwareNoError == nullDevice.setMute(true, channel: 0, scope: scope))
            #expect(nullDevice.isMainChannelMuted(scope: scope) == true)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func preferredChannelsForStereo(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)
            var preferredChannels = try #require(nullDevice.preferredChannelsForStereo(scope: scope))

            #expect(preferredChannels.left == 1)
            #expect(preferredChannels.right == 2)

            #expect(
                kAudioHardwareNoError
                    == nullDevice.setPreferredChannelsForStereo(channels: StereoPair(left: 1, right: 1), scope: scope))
            preferredChannels = try #require(nullDevice.preferredChannelsForStereo(scope: scope))

            #expect(preferredChannels.left == 1)
            #expect(preferredChannels.right == 1)

            #expect(
                kAudioHardwareNoError
                    == nullDevice.setPreferredChannelsForStereo(channels: StereoPair(left: 2, right: 2), scope: scope))
            preferredChannels = try #require(nullDevice.preferredChannelsForStereo(scope: scope))

            #expect(preferredChannels.left == 2)
            #expect(preferredChannels.right == 2)

            #expect(
                kAudioHardwareNoError
                    == nullDevice.setPreferredChannelsForStereo(channels: StereoPair(left: 1, right: 2), scope: scope))
            preferredChannels = try #require(nullDevice.preferredChannelsForStereo(scope: scope))
            #expect(preferredChannels.left == 1)
            #expect(preferredChannels.right == 2)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func virtualMainVolumeOutput(scope: Scope) async throws {
            var devices = try await hardwareManager.allDevices()

            devices = devices.filter {
                $0.canSetVirtualMainVolume(scope: scope)
            }

            for device in devices {
                #expect(kAudioHardwareNoError == device.setVirtualMainVolume(0.0, scope: scope))
                #expect(device.virtualMainVolume(scope: scope) == 0.0)

                guard let dB = device.virtualMainVolumeInDecibels(scope: scope) else {
                    Log.error("Failed virtualMainVolumeInDecibels for", device.name)
                    continue
                }

                #expect(dB < 0) // this value is different for different devices

                #expect(kAudioHardwareNoError == device.setVirtualMainVolume(0.5, scope: scope))
                let virtualMainVolume = try #require(device.virtualMainVolume(scope: scope))

                #expect(
                    virtualMainVolume.isApproximatelyEqual(to: 0.5, relativeTolerance: 0.001) == true,
                    "virtualMainVolume is \(virtualMainVolume) for \(device.name) \(scope)",
                )

                _ = try #require(device.virtualMainVolumeInDecibels(scope: scope))
            }
        }

        @Test func virtualMainBalance() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(!nullDevice.canSetVirtualMainBalance(scope: .output))
            #expect(!nullDevice.canSetVirtualMainBalance(scope: .input))

            #expect(kAudioHardwareNoError != nullDevice.setVirtualMainBalance(0.0, scope: .output))
            #expect(nullDevice.virtualMainBalance(scope: .output) == nil)

            #expect(kAudioHardwareNoError != nullDevice.setVirtualMainBalance(0.0, scope: .input))
            #expect(nullDevice.virtualMainBalance(scope: .input) == nil)
        }

        @Test func dataSource() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.dataSource(scope: .output) != nil)
            #expect(nullDevice.dataSource(scope: .input) != nil)
        }

        @Test func dataSources() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.dataSources(scope: .output) != nil)
            #expect(nullDevice.dataSources(scope: .input) != nil)
        }

        @Test func dataSourceName() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.dataSourceName(dataSourceID: 0, scope: .output) == "Data Source Item 0")
            #expect(nullDevice.dataSourceName(dataSourceID: 1, scope: .output) == "Data Source Item 1")
            #expect(nullDevice.dataSourceName(dataSourceID: 2, scope: .output) == "Data Source Item 2")
            #expect(nullDevice.dataSourceName(dataSourceID: 3, scope: .output) == "Data Source Item 3")
            #expect(nullDevice.dataSourceName(dataSourceID: 4, scope: .output) == nil)

            #expect(nullDevice.dataSourceName(dataSourceID: 0, scope: .input) == "Data Source Item 0")
            #expect(nullDevice.dataSourceName(dataSourceID: 1, scope: .input) == "Data Source Item 1")
            #expect(nullDevice.dataSourceName(dataSourceID: 2, scope: .input) == "Data Source Item 2")
            #expect(nullDevice.dataSourceName(dataSourceID: 3, scope: .input) == "Data Source Item 3")
            #expect(nullDevice.dataSourceName(dataSourceID: 4, scope: .input) == nil)
        }

        @Test func clockSource() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.clockSourceID == nil)
            #expect(nullDevice.clockSourceIDs == nil)
            #expect(nullDevice.clockSourceName == nil)
            #expect(nullDevice.clockSourceNames == nil)
            #expect(nullDevice.clockSourceName(clockSourceID: 0) == nil)
            #expect(kAudioHardwareNoError != nullDevice.setClockSourceID(0))
        }

        @Test func clockDomain() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.clockDomain == 0)
        }

        /// The Null device counts frames by the host clock, so the two advance together.
        @Test func currentTimeAdvancesOnlyWhileRunning() async throws {
            let nullDevice = try #require(nullDevice)
            let device = AudioDeviceReference(objectID: nullDevice.objectID)
            let sampleRate = try #require(device.nominalSampleRate)
            #expect(device.currentTime == nil)

            let hasRun = Locked(false)
            var proc: AudioDeviceIOProcID?
            try #require(noErr == AudioDeviceCreateIOProcIDWithBlock(&proc, device.objectID, nil) { _, _, _, _, _ in
                hasRun.set(true)
            })
            let id = try #require(proc)
            defer { AudioDeviceDestroyIOProcID(device.objectID, id) }
            try #require(noErr == AudioDeviceStart(device.objectID, id))
            defer { AudioDeviceStop(device.objectID, id) }

            try await waitUntil("the device runs") { hasRun.value }
            let first = try #require(device.currentTime)
            // The stretch of time that is measured.
            try await wait(sec: 0.5)
            let second = try #require(device.currentTime)

            let byDevice = (second.mSampleTime - first.mSampleTime) / sampleRate
            let byClock = AVAudioTime.seconds(forHostTime: second.mHostTime - first.mHostTime)
            #expect(byClock >= 0.5)
            #expect(abs(byDevice - byClock) < 0.001)
        }

        /// The buffer is 512 frames, so counting it would show.
        @Test(arguments: [Scope.output, Scope.input])
        func deviceAndStreamLatency(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)

            await #expect(nullDevice.deviceAndStreamLatency(scope: scope) == 0)
        }

        @Test func totalLatency() async throws {
            let nullDevice = try #require(nullDevice)

            await #expect(nullDevice.latency(scope: .output) == 512)
            await #expect(nullDevice.latency(scope: .input) == 512)
        }

        @Test func safetyOffset() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.safetyOffset(scope: .output) == 0)
            #expect(nullDevice.safetyOffset(scope: .input) == 0)
        }

        @Test func bufferFrameSize() async throws {
            let nullDevice = try #require(nullDevice)

            // The IO buffer is generally 512 by default. Also the case
            // for the NullAudio.driver
            #expect(nullDevice.bufferFrameSize(scope: .output) == 512)
            #expect(nullDevice.bufferFrameSize(scope: .input) == 512)
        }

        @Test func hogMode() async throws {
            let nullDevice = try #require(nullDevice)

            #expect(nullDevice.hogModePID == -1)
            #expect(kAudioHardwareNoError == nullDevice.setHogMode())
            #expect(nullDevice.hogModePID == pid_t(ProcessInfo.processInfo.processIdentifier))
            #expect(kAudioHardwareNoError == nullDevice.unsetHogMode())
            #expect(nullDevice.hogModePID == -1)
        }

        @Test(arguments: [Scope.output, Scope.input])
        func streams(scope: Scope) async throws {
            let nullDevice = try #require(nullDevice)

            await #expect(nullDevice.streams(scope: scope)?.count == 1)
        }
    }
}

// MARK: - Sample Rate

extension HardwareSuite.NullDeviceTests {
    @Test(arguments: [Scope.output, Scope.input])
    func getNominalSampleRates(scope: Scope) async throws {
        let nullDevice = try #require(nullDevice)

        let rates = try #require(nullDevice.getNominalSampleRates(scope: scope))

        #expect(rates == [44100, 48000])
    }

    @Test(arguments: [44100, 48000] as [Float64])
    func setNominalSampleRate(sampleRate: Float64) async throws {
        let nullDevice = try #require(nullDevice)

        // resetNullDeviceState() leaves the device at 44100, so that argument has no change to
        // observe until the device is moved off it first.
        if nullDevice.nominalSampleRate == sampleRate {
            try await nullDevice.sampleRateUpdater.updateAndWait(sampleRate: sampleRate == 44100 ? 48000 : 44100)
        }

        #expect(nullDevice.nominalSampleRates?.contains(sampleRate) == true)

        /// while this call appears to be synchronous it is not
        #expect(kAudioHardwareNoError == nullDevice.setNominalSampleRate(sampleRate))
        #expect(nullDevice.nominalSampleRate != sampleRate) // expect it to not be ready yet
        #expect(nullDevice.actualSampleRate != sampleRate)

        try await wait(sec: 2) {
            nullDevice.nominalSampleRate == sampleRate && nullDevice.actualSampleRate == sampleRate
        }

        #expect(nullDevice.nominalSampleRate == sampleRate)
        #expect(nullDevice.actualSampleRate == sampleRate)
    }
}
