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
final class MockAudioBackend: AudioObjectBackend, @unchecked Sendable {
    // MARK: - PropertyKey

    struct PropertyKey: Hashable {
        let objectID: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement
    }

    // MARK: - Storage

    /// Raw byte storage for each property.
    private var properties = [PropertyKey: Data]()

    /// String values stored separately for proper CFString handling.
    private var stringProperties = [PropertyKey: String]()

    /// Which properties exist (for hasProperty queries).
    private var existingProperties = Set<PropertyKey>()

    /// Which properties are settable.
    private var settableProperties = Set<PropertyKey>()

    /// Records of set calls for verification.
    private(set) var setCalls = [PropertyKey: Data]()

    /// Registered listener procs. Locked because the HAL's stand-in fires them from another thread.
    private let listenerRecords = OSAllocatedUnfairLock<[ListenerRecord]>(initialState: [])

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
        existingProperties.insert(key)

        var mutableValue = value
        let data = withUnsafeBytes(of: &mutableValue) { Data($0) }
        properties[key] = data

        if settable {
            settableProperties.insert(key)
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
        existingProperties.insert(key)
        stringProperties[key] = value

        if settable { settableProperties.insert(key) }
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
        existingProperties.insert(key)

        let data = values.withUnsafeBufferPointer { bufferPtr in
            Data(bytes: bufferPtr.baseAddress!, count: MemoryLayout<T>.stride * values.count)
        }
        properties[key] = data

        if settable { settableProperties.insert(key) }
    }

    /// Mark a property as existing but with no data (for hasProperty-only checks).
    func markExists(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) {
        let key = PropertyKey(objectID: objectID, selector: selector, scope: scope, element: element)
        existingProperties.insert(key)
    }

    // MARK: - AudioObjectBackend Conformance

    func hasProperty(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress
    ) -> Bool {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)
        return existingProperties.contains(key)
    }

    func isPropertySettable(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        isSettable: inout DarwinBoolean
    ) -> OSStatus {
        let key = PropertyKey(objectID: objectID, selector: address.mSelector,
                              scope: address.mScope, element: address.mElement)
        guard existingProperties.contains(key) else { return kAudioHardwareBadObjectError }
        isSettable = DarwinBoolean(settableProperties.contains(key))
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

        if stringProperties[key] != nil {
            dataSize = UInt32(MemoryLayout<CFString>.size)
            return kAudioHardwareNoError
        }

        guard let data = properties[key] else { return kAudioHardwareBadObjectError }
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

        // Handle CFString properties with proper ARC semantics
        if let string = stringProperties[key] {
            let cfString = string as CFString
            // Write the CFString reference into the data pointer using ARC-safe assignment.
            // The data pointer is expected to point to a CFString variable.
            let typedPtr = data.assumingMemoryBound(to: CFString.self)
            typedPtr.pointee = cfString
            dataSize = UInt32(MemoryLayout<CFString>.size)
            return kAudioHardwareNoError
        }

        guard let stored = properties[key] else { return kAudioHardwareBadObjectError }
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
        guard settableProperties.contains(key) else { return kAudioHardwareBadObjectError }
        let newData = Data(bytes: data, count: Int(dataSize))
        setCalls[key] = newData
        properties[key] = newData
        return kAudioHardwareNoError
    }

    func addPropertyListener(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        listener: AudioObjectPropertyListenerProc,
        clientData: UnsafeMutableRawPointer?
    ) -> OSStatus {
        let record = ListenerRecord(objectID: objectID, listener: listener, clientData: clientData)
        listenerRecords.withLock { $0.append(record) }
        return kAudioHardwareNoError
    }

    func removePropertyListener(
        _ objectID: AudioObjectID,
        address: inout AudioObjectPropertyAddress,
        listener: AudioObjectPropertyListenerProc,
        clientData: UnsafeMutableRawPointer?
    ) -> OSStatus {
        let clientAddress = UInt(bitPattern: clientData)

        listenerRecords.withLock { records in
            if let index = records.firstIndex(where: {
                $0.objectID == objectID && UInt(bitPattern: $0.clientData) == clientAddress
            }) {
                records.remove(at: index)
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
        listenerRecords.withLock { $0.filter { $0.objectID == objectID } }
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
