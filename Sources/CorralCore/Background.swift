import Foundation

/// Work that blocks a thread, like waiting for git, done off the caller's actor.
public enum Background {
    public static func run<T: Sendable>(_ priority: DispatchQoS.QoSClass, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: priority).async { continuation.resume(returning: work()) }
        }
    }

    /// Does `work` on each item, at most `limit` at once, handing each result over on the
    /// caller's actor as it's done, in whatever order that is. `starting` hears of each item just
    /// before its work begins. Cancelled, or once `goesOn` says no, it starts nothing more and
    /// returns when what's under way is done: nothing is ever cut short in the middle. A
    /// cancelled one hands nothing more over either.
    public static func each<Item: Sendable, Result: Sendable>(
        _ items: some Sequence<Item>, limit: Int, _ priority: DispatchQoS.QoSClass, isolation: isolated (any Actor)? = #isolation,
        starting: (Item) -> Void = { _ in }, while goesOn: () -> Bool = { true },
        _ work: @escaping @Sendable (Item) -> Result, done: (Item, Result) -> Void
    ) async {
        await withTaskGroup(of: (Item, Result).self) { group in
            var rest = items.makeIterator()
            func next() {
                guard !Task.isCancelled, goesOn(), let item = rest.next() else { return }
                starting(item)
                group.addTask { (item, await run(priority) { work(item) }) }
            }
            for _ in 0..<limit { next() }
            while let (item, result) = await group.next(isolation: isolation) {
                if !Task.isCancelled { done(item, result) }
                next()
            }
        }
    }
}
