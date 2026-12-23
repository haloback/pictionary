import Foundation

/// Where slow image work runs. Rendering and Apple's Vision block the thread they're on, and Vision waits for
/// a thread of Swift's shared pool to finish. That pool only has one thread per core, so a few blocked jobs
/// there could stop the whole app for good. These queues have threads of their own.
enum Heavy {
    enum Lane {
        /// Someone is waiting for it.
        case userInitiated
        /// Nice to have; never holds up the other lane.
        case utility
    }

    private static let front = queue("front", .userInitiated, 4)
    private static let back = queue("back", .utility, 2)

    private static func queue(_ name: String, _ qos: QualityOfService, _ width: Int) -> OperationQueue {
        let q = OperationQueue()
        q.name = "colophon.heavy.\(name)"
        q.qualityOfService = qos
        q.maxConcurrentOperationCount = width
        return q
    }

    private static func add(_ lane: Lane, _ work: @escaping @Sendable () -> Void) {
        (lane == .userInitiated ? front : back).addOperation { autoreleasepool { work() } }
    }

    /// Runs the work and forgets about it.
    static func start(_ lane: Lane, _ work: @escaping @Sendable () -> Void) { add(lane, work) }

    /// Runs the work and waits for its result without holding a pool thread.
    static func run<T>(_ lane: Lane, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in add(lane) { c.resume(returning: work()) } }
    }

    /// Like `run`, for work that can quit early: the closure is handed a check that turns true once the task is cancelled.
    static func run<T>(_ lane: Lane, stoppable work: @escaping @Sendable (@escaping @Sendable () -> Bool) -> T) async -> T {
        let flag = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in add(lane) { c.resume(returning: work { flag.isSet }) } }
        } onCancel: { flag.set() }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func set() { lock.lock(); on = true; lock.unlock() }
    }
}
