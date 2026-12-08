// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-audio-hardware

import Foundation
import os

/// Records the objects of the named notifications in arrival order.
///
/// Observers are registered in `init`, so nothing posted after it returns is missed.
final class NotificationRecorder<Value: Sendable>: @unchecked Sendable {
    private let values = OSAllocatedUnfairLock<[Value]>(initialState: [])
    private var tokens = [NSObjectProtocol]()

    init(names: [Notification.Name], transform: @escaping @Sendable (Any?) -> Value?) {
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [values] notification in
                guard let value = transform(notification.object) else { return }
                values.withLock { $0.append(value) }
            }
            tokens.append(token)
        }
    }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }

    var recorded: [Value] { values.withLock { $0 } }

    func removeAll() { values.withLock { $0.removeAll() } }

    /// Polls until `count` values have arrived or `timeout` elapses, and returns what arrived.
    @discardableResult
    func wait(forCount count: Int, timeout: TimeInterval) async throws -> [Value] {
        let deadline = Date().addingTimeInterval(timeout)

        while recorded.count < count, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        return recorded
    }
}

/// Runs `body` on a new `Thread`, standing in for the HAL's notification thread, and resumes
/// when it returns.
func runOnThread(_ body: @escaping @Sendable () -> Void) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let thread = Thread {
            body()
            continuation.resume()
        }
        thread.start()
    }
}
