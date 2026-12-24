// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import CoreAudio
import os
@testable import SPFKAudioHardware

/// A mock backend that returns preconfigured property data for testing.
///
/// Stores properties keyed by `(objectID, selector, scope, element)` and returns
/// them through the `AudioObjectBackend` protocol interface. Supports registering
/// scalar values, string (CFString) values, and array values.
///
/// Usage:
/// ```swift
/// let mock = MockAudioBackend()
/// mock.register(objectID: 42, selector: kAudioDevicePropertyTransportType, value: kAudioDeviceTransportTypeVirtual)
/// AudioBackend._setForTesting(mock)
/// ```
final class MockAudioBackend: AudioObjectBackend, Sendable {
    // MARK: - PropertyKey

    struct PropertyKey: Hashable {
        let objectID: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement
    }

    // MARK: - Storage

    /// Locked because the backend is process-wide: suites that do not install it read it while
    /// others register into it, and listeners fire from another thread.
    private struct State {
        /// Raw byte storage for each property.
        var properties = [PropertyKey: Data]()

        /// String values stored separately for proper CFString handling.
        var stringProperties = [PropertyKey: String]()

        /// Which properties exist (for hasProperty queries).
        var existingProperties = Set<PropertyKey>()

        /// Which properties are settable.
        var settableProperties = Set<PropertyKey>()

        /// Records of set calls for verification.
        var setCalls = [PropertyKey: Data]()

        var listenerRecords = [ListenerRecord]()

        var onRead: (@Sendable (PropertyKey) -> Void)?
        var onSet: (@Sendable (PropertyKey) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Records of set calls for verification.
    var setCalls: [PropertyKey: Data] { state.withLock { $0.setCalls } }

    /// Runs on the reading thread before each `getPropertyData`, so a test can count or stall reads.
    func setReadHandler(_ handler: (@Sendable (PropertyKey) -> Void)?) {
        state.withLock { $0.onRead = handler }
    }

    /// Runs on the setting thread after each successful set, before the set returns.
    func setSetHandler(_ handler: (@Sendable (PropertyKey) -> Void)?) {
        state.withLock { $0.onSet = handler }
    }

    // MARK: - Registration API

    /// Register a scalar property value (UInt32, Int32, Float32, Float64, etc.).
    func register<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        value: T,
        settable: Bool = false
    ) {
        let key = PropertyKey(objectID: objectID, selector: selector, scope: scope, element: element)

        var mutableValue = value
        let data = withUnsafeBytes(of: &mutableValue) { Data($0) }

        state.withLock {
            $0.existingProperties.insert(key)
            $0.properties[key] = data
            if settable { $0.settableProperties.insert(key) }
        }
    }

    /// Register a CFString property (e.g., UID, name, manufacturer).
    ///
    /// String properties are stored separately and written through the CFString
    /// reference mechanism with proper ARC semantics when `getPropertyData` is called.
    func registerString(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        value: String,
        settable: Bool = false
    ) {
        let key = PropertyKey(objectID: objectID, selector: selector, scope: scope, element: element)

        state.withLock {
            $0.existingProperties.insert(key)
            $0.stringProperties[key] = value
            if settable { $0.settableProperties.insert(key) }
        }
    }

    /// Register an array property (e.g., preferredChannelsForStereo, clockSourceIDs).
    func registerArray<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        values: [T],
        settable: Bool = false
    ) {
        let key = PropertyKey(objectID: objectID, selector: selector, scope: scope, element: element)

        let data = values.withUnsafeBufferPointer { bufferPtr in
            Data(bytes: bufferPtr.baseAddress!, count: MemoryLayout<T>.stride * values.count)
        }

        state.withLock {
            $0.existingProperties.insert(key)
            $0.properties[key] = data
            if settable { $0.settableProperties.insert(key) }
        }
    }

    /// Mark a property as existing but with no data (for hasProperty-only checks).
    func markExists(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) {
        let key = PropertyKey(objectID: objectID, selector: selector, scope: scope, element: element)
        state.withLock { _ = $0.existingProperties.insert(key) }
    }

    // MARK: - AudioObjectBackend Conformance

    func hasProperty(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress
    ) -> Bool {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)
        return state.withLock { $0.existingProperties.contains(key) }
    }

    func isPropertySettable(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        isSettable: inout DarwinBoolean
    ) -> OSStatus {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)
        let (exists, settable) = state.withLock {
            ($0.existingProperties.contains(key), $0.settableProperties.contains(key))
        }
        guard exists else { return kAudioHardwareBadObjectError }
        isSettable = DarwinBoolean(settable)
        return kAudioHardwareNoError
    }

    func getPropertyDataSize(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        qualifierDataSize: UInt32,
        qualifierData: UnsafeRawPointer?,
        dataSize: inout UInt32
    ) -> OSStatus {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)

        let (string, data) = state.withLock { ($0.stringProperties[key], $0.properties[key]) }

        if string != nil {
            dataSize = UInt32(MemoryLayout<CFString>.size)
            return kAudioHardwareNoError
        }

        guard let data else { return kAudioHardwareBadObjectError }
        dataSize = UInt32(data.count)
        return kAudioHardwareNoError
    }

    func getPropertyData(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        qualifierDataSize: UInt32,
        qualifierData: UnsafeRawPointer?,
        dataSize: inout UInt32,
        data: UnsafeMutableRawPointer
    ) -> OSStatus {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)

        state.withLock { $0.onRead }?(key)

        let (string, stored) = state.withLock { ($0.stringProperties[key], $0.properties[key]) }

        // Handle CFString properties with proper ARC semantics
        if let string {
            let cfString = string as CFString
            // Write the CFString reference into the data pointer using ARC-safe assignment.
            // The data pointer is expected to point to a CFString variable.
            let typedPtr = data.assumingMemoryBound(to: CFString.self)
            typedPtr.pointee = cfString
            dataSize = UInt32(MemoryLayout<CFString>.size)
            return kAudioHardwareNoError
        }

        guard let stored else { return kAudioHardwareBadObjectError }
        let copySize = min(Int(dataSize), stored.count)
        stored.withUnsafeBytes { ptr in
            data.copyMemory(from: ptr.baseAddress!, byteCount: copySize)
        }
        dataSize = UInt32(stored.count)
        return kAudioHardwareNoError
    }

    func setPropertyData(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        qualifierDataSize: UInt32,
        qualifierData: UnsafeRawPointer?,
        dataSize: UInt32,
        data: UnsafeRawPointer
    ) -> OSStatus {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)
        let newData = Data(bytes: data, count: Int(dataSize))

        let isSettable = state.withLock {
            guard $0.settableProperties.contains(key) else { return false }
            $0.setCalls[key] = newData
            $0.properties[key] = newData
            return true
        }
        guard isSettable else { return kAudioHardwareBadObjectError }

        state.withLock { $0.onSet }?(key)
        return kAudioHardwareNoError
    }

    func addPropertyListener(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        listener: AudioObjectPropertyListenerProc,
        clientData: UnsafeMutableRawPointer?
    ) -> OSStatus {
        let record = ListenerRecord(objectID: objectID, listener: listener, clientData: clientData)
        state.withLock { $0.listenerRecords.append(record) }
        return kAudioHardwareNoError
    }

    func removePropertyListener(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        listener: AudioObjectPropertyListenerProc,
        clientData: UnsafeMutableRawPointer?
    ) -> OSStatus {
        let clientAddress = UInt(bitPattern: clientData)

        state.withLock { state in
            if let index = state.listenerRecords.firstIndex(where: {
                $0.objectID == objectID && UInt(bitPattern: $0.clientData) == clientAddress
            }) {
                state.listenerRecords.remove(at: index)
            }
        }
        return kAudioHardwareNoError
    }
}

// MARK: - Firing property changes

extension MockAudioBackend {
    /// A registered listener proc. Pointers are only compared and passed back to the proc.
    struct ListenerRecord: @unchecked Sendable {
        let objectID: AudioObjectID
        let listener: AudioObjectPropertyListenerProc
        let clientData: UnsafeMutableRawPointer?
    }

    /// The listeners currently registered for `objectID`.
    func listeners(for objectID: AudioObjectID) -> [ListenerRecord] {
        state.withLock { $0.listenerRecords.filter { $0.objectID == objectID } }
    }

    /// Calls every listener registered for `objectID`, as the HAL does on its own thread.
    func fire(objectID: AudioObjectID, addresses: [AudioObjectPropertyAddress]) {
        // Called outside the lock: a proc may reach code that adds or removes a listener.
        for record in listeners(for: objectID) {
            Self.call(record, addresses: addresses)
        }
    }

    /// Calls a captured listener whether or not it is still registered: a callback already in flight
    /// when the listener was removed.
    func fireUnconditionally(_ record: ListenerRecord, addresses: [AudioObjectPropertyAddress]) {
        Self.call(record, addresses: addresses)
    }

    private static func call(_ record: ListenerRecord, addresses: [AudioObjectPropertyAddress]) {
        addresses.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = record.listener(record.objectID, UInt32(buffer.count), base, record.clientData)
        }
    }
}
