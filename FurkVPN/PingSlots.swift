import Foundation

/**
 * The queue of the ping buttons. [starts] pings begin at a time, as they always did. One that has no
 * answer after [startNs] (a blocked server takes the whole timeout, 5 seconds) steps aside into a place
 * to wait and lets the next one begin: before, it kept its place, and with a dozen such servers in a
 * subscription the ones after them waited 20 seconds for their turn to show 80 ms. With every place to
 * wait taken, a slow ping keeps its place among the starting ones, the way it used to be.
 *
 * One for the app: a ping goes on after its run is restarted (the core can't be interrupted) and keeps
 * its place until it ends. The step aside is timed by a task of its own, not a child of the caller's:
 * in a cancelled run the sleep would end at once.
 */
@MainActor
final class PingSlots {
    private let starts: Int
    private let startNs: UInt64
    /** Places taken: among the starting ones, and to wait. */
    private(set) var starting = 0
    private(set) var waiting = 0
    private var queue: [CheckedContinuation<Void, Never>] = []

    init(starts: Int = 6, startNs: UInt64 = 1_000_000_000) {
        self.starts = starts
        self.startNs = startNs
    }

    private final class Place {
        var waiting = false
        var done = false
    }

    /**
     * Runs [measure] in its turn. [waits]: with this many pings waiting already, this one does not step
     * aside (the callers of one queue may allow different numbers; the places are counted together).
     */
    func run(waits: Int, _ measure: @MainActor () async -> Void) async {
        if starting < starts {
            starting += 1
        } else {
            // The place is handed over taken, by the one that leaves it.
            await withCheckedContinuation { queue.append($0) }
        }
        let place = Place()
        let aside = Task { @MainActor [startNs] in
            try? await Task.sleep(nanoseconds: startNs)
            guard !Task.isCancelled, !place.done, self.waiting < waits else { return }
            self.waiting += 1
            place.waiting = true
            self.freeStart()
        }
        await measure()
        place.done = true
        aside.cancel()
        if place.waiting { waiting -= 1 } else { freeStart() }
    }

    private func freeStart() {
        if queue.isEmpty { starting -= 1 } else { queue.removeFirst().resume() }
    }
}
