// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware
// Based on SimplyCoreAudio by Ruben Nine (c) 2014-2024. Revision History at https://github.com/rnine/SimplyCoreAudio

import CoreAudio
import Foundation
import SPFKBase

// MARK: - Latency Functions

extension AudioDevice {
    /// Convenience function to return the total latency in frames of an AudioDevice
    ///
    /// The latency for a scope is determined by the **sum** of the following properties:
    ///
    /// * kAudioDevicePropertySafetyOffset
    /// * kAudioStreamPropertyLatency
    /// * kAudioDevicePropertyLatency
    /// * kAudioDevicePropertyBufferFrameSize
    ///
    /// Not for placing audio by the time stamps an IOProc receives: those already include the safety
    /// offset and the buffer. Use ``deviceAndStreamLatency(scope:)`` there.
    ///
    /// - Parameter scope: A scope.
    ///
    /// - Returns: A `UInt32` value with the total frames of latency in the device.
    ///
    public func latency(scope: Scope) async -> UInt32 {
        var sum: UInt32 = 0

        if let allStreams = await streams(scope: scope) {
            // sum all of them or just take the first stream?
            // it only ever seems to return 1 stream
            let frames = allStreams.compactMap { $0.latency }
            sum = frames.reduce(0, +)
        }

        if let frames = deviceLatency(scope: scope) {
            sum += frames
        }

        if let frames = safetyOffset(scope: scope) {
            sum += frames
        }

        if let frames = bufferFrameSize(scope: scope) {
            sum += frames
        }

        return sum
    }

    /// [PresentationLatency]:
    /// https://developer.apple.com/documentation/avfaudio/avaudioionode/1385631-presentationlatency "PresentationLatency"
    ///
    /// Convenience function to return the total latency in seconds.
    ///
    /// See: [PresentationLatency]
    ///
    ///  - Parameter scope: A scope.
    ///
    /// - Returns: *(optional)* The total summed latency in seconds based on the device's
    /// current sample rate or nil if the sample rate wasn't determined.
    public func presentationLatency(scope: Scope) async -> TimeInterval? {
        guard let sampleRate = actualSampleRate else {
            Log.debug("Unable to get actualSampleRate from device")
            return nil
        }

        let totalFrames = await latency(scope: scope)
        return TimeInterval(totalFrames) / sampleRate
    }
}

extension AudioDevice {
    /// The latency in frames for the specified scope.
    /// Corresponds to the CoreAudio `kAudioDevicePropertyLatency` property
    ///
    /// - Parameter scope: A scope.
    ///
    /// - Returns: *(optional)* A `UInt32` value with the latency in frames.
    public func deviceLatency(scope: Scope) -> UInt32? {
        guard let address = validAddress(selector: kAudioDevicePropertyLatency,
                                         scope: scope.propertyScope) else { return nil }

        return getProperty(address: address)
    }

    /// The frames between an IOProc's time stamp and the sound at the device: ``deviceLatency(scope:)``
    /// plus the stream's own latency, without the safety offset and the buffer.
    ///
    /// Where a device's streams differ, the largest is used.
    ///
    /// - Parameter scope: A scope.
    ///
    /// - Returns: *(optional)* A `UInt32` value with the latency in frames, or nil when the device's
    /// own latency or its streams cannot be read.
    public func deviceAndStreamLatency(scope: Scope) async -> UInt32? {
        guard let deviceLatency = deviceLatency(scope: scope),
              let streams = await streams(scope: scope) else { return nil }

        return deviceLatency + (streams.compactMap(\.latency).max() ?? 0)
    }

    /// The safety offset frames for the specified scope.
    ///
    /// Corresponds to the CoreAudio `kAudioDevicePropertySafetyOffset` property
    ///
    /// - Parameter scope: A scope.
    ///
    /// - Returns: *(optional)* A `UInt32` value with the safety offset in frames.
    public func safetyOffset(scope: Scope) -> UInt32? {
        guard let address = validAddress(selector: kAudioDevicePropertySafetyOffset,
                                         scope: scope.propertyScope) else { return nil }

        return getProperty(address: address)
    }

    /// The current size of the IO Buffer
    ///
    /// Corresponds to the CoreAudio `kAudioDevicePropertyBufferFrameSize` property
    ///
    /// - Parameter scope: A scope.
    ///
    /// - Returns: *(optional)* A `UInt32` value that indicates the number of frames in the IO buffers.
    public func bufferFrameSize(scope: Scope) -> UInt32? {
        guard let address = validAddress(selector: kAudioDevicePropertyBufferFrameSize,
                                         scope: scope.propertyScope) else { return nil }

        return getProperty(address: address)
    }

    /// Set the current size of the IO Buffer
    ///
    /// - Parameter frameSize: A valid buffer size.
    /// - Parameter scope: A scope.
    ///
    /// - Returns: An `OSStatus` indicating success or failure.
    @discardableResult
    public func setBufferFrameSize(_ frameSize: UInt32, scope: Scope) -> OSStatus {
        guard let address = validAddress(
            selector: kAudioDevicePropertyBufferFrameSize,
            scope: scope.propertyScope
        ) else { return kAudioHardwareBadObjectError }

        return setProperty(address: address, value: frameSize)
    }

    /// A common array of UInt32 values representing the available
    /// IO buffer size options for the AudioStream containing the given element.
    ///
    /// - Parameter scope: A scope.
    ///
    /// - Returns: An array of common buffer sizes within the defined range such as 32 ... 1024
    public func bufferFrameSizeRange(scope: Scope) -> [UInt32]? {
        guard let address = validAddress(selector: kAudioDevicePropertyBufferFrameSizeRange,
                                         scope: scope.propertyScope) else { return nil }

        var bufferSizes = [UInt32]()
        var ranges = [AudioValueRange]()
        let status = getPropertyDataArray(address, value: &ranges, andDefaultValue: AudioValueRange())

        guard noErr == status,
              let firstRange = ranges.first else { return nil }

        // limit it to these common sizes
        let possibleBufferSizes: [UInt32] = [
            16, 32, 64, 128, 256,
            512, 1024, 2048, 4096,
        ]

        guard let lowerBound = possibleBufferSizes.first,
              let upperBound = possibleBufferSizes.last else { return nil }

        let startValue = UInt32(firstRange.mMinimum + 15) & ~15
        if !bufferSizes.contains(startValue) {
            bufferSizes.append(startValue)
        }

        var size: UInt32 = startValue <= lowerBound ? startValue : lowerBound

        while size <= upperBound {
            for range in ranges {
                let min = UInt32(range.mMinimum)
                let max = UInt32(range.mMaximum)

                if size >= min, size <= max,
                   possibleBufferSizes.contains(size),
                   !bufferSizes.contains(size)
                {
                    bufferSizes.append(size)
                }
            }
            size *= 2
        }

        return bufferSizes.sorted()
    }
}
