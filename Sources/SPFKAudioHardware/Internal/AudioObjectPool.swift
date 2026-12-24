// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware
// Based on SimplyCoreAudio by Ruben Nine (c) 2014-2024. Revision History at https://github.com/rnine/SimplyCoreAudio

import CoreAudio
import Foundation
import SPFKBase

/// Singleton AudioObjectPool which stores devices and streams. Everything is internal except
/// for the lookup()
public actor AudioObjectPool {
    public static let shared = AudioObjectPool()

    private var pool = [AudioObjectID: any AudioPropertyListenerModel]()
    private var listeners = [AudioObjectID: AudioObjectPropertyListener]()

    /// Every listener's notifications, in the order the HAL delivered them.
    private let notifications: AsyncStream<any PropertyAddressNotification>.Continuation

    private init() {
        let (stream, continuation) = AsyncStream.makeStream(of: (any PropertyAddressNotification).self)
        notifications = continuation

        // Lives as long as the pool, which is a singleton.
        Task {
            for await notification in stream {
                await Self.post(notification)
            }
        }
    }

    func get<O: AudioPropertyListenerModel>(_ id: AudioObjectID) -> O? {
        pool[id] as? O
    }

    func insert(_ audioObject: some AudioPropertyListenerModel, for id: AudioObjectID) {
        guard pool[id]?.objectID != audioObject.objectID else {
            return // already in the pool
        }

        pool[id] = audioObject
    }

    /// Removes the object and the streams it owns, with their listeners.
    func remove(_ id: AudioObjectID) {
        let streamIDs = pool.values.compactMap { $0 as? AudioStream }
            .filter { $0.owningObjectID == id }
            .map(\.objectID)

        for id in [id] + streamIDs {
            do {
                try listeners[id]?.stop()
            } catch {
                Log.error(error)
            }

            listeners.removeValue(forKey: id)
            pool.removeValue(forKey: id)
        }
    }

    func removeAll() {
        stopListening()

        guard pool.isNotEmpty else {
            return
        }

        pool.removeAll()
    }
}

extension AudioObjectPool {
    func startListening() {
        guard pool.isNotEmpty else {
            Log.error("No objects in pool")
            return
        }

        for item in pool {
            startListening(to: item.value)
        }
    }

    func startListening(to audioObject: any AudioPropertyListenerModel) {
        let id = audioObject.objectID

        guard listeners[id] == nil else {
            return
        }

        let listener = AudioObjectPropertyListener(
            notificationType: audioObject.notificationType,
            objectID: id,
            eventHandler: { [notifications, weak device = audioObject as? AudioDevice] notification in
                // Before posting, so an observer of the rename reads the new name.
                if case .deviceNameDidChange = notification as? AudioDeviceNotification {
                    device?.refreshName()
                }

                notifications.yield(notification)
            }
        )

        do {
            try listener.start()
            listeners[id] = listener

        } catch let error as NSError {
            Log.error("Error adding listener for \(audioObject)", error)
        }
    }

    func stopListening() {
        guard listeners.isNotEmpty else { return }

        Log.debug("removing \(listeners.count) listeners for", pool.count, "devices")

        for listener in listeners {
            do {
                try listener.value.stop()
            } catch let error as NSError {
                Log.error(error)
            }
        }

        listeners.removeAll()
    }
}

extension AudioObjectPool {
    @MainActor private static func post(_ notification: any PropertyAddressNotification) {
        NotificationCenter.default.post(
            name: notification.name,
            object: notification
        )
    }
}

extension AudioObjectPool {
    /// Returns an `AudioPropertyListenerModel` by providing a valid audio device identifier.
    ///
    /// - Parameter id: An audio device identifier.
    /// - Note: If identifier is not valid, `nil` will be returned.
    public func lookup<O: AudioPropertyListenerModel>(id: AudioObjectID) async throws -> O {
        if let device: O = get(id) {
            return device
        }

        let device = try await O(objectID: id)

        // A lookup that overlapped this one's suspension may have pooled the ID first.
        if let pooled: O = get(id) {
            return pooled
        }

        insert(device, for: id)

        return device
    }
}
