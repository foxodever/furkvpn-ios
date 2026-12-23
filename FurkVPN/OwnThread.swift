import Foundation

/**
 * A call that waits for the network without giving its thread back (the core's ping: up to the whole timeout)
 * has no place on the threads Swift runs tasks on: there are only as many of those as the processor has
 * cores, and whatever else needs one — a request to the site, the white list check — waits until a ping ends.
 * Six pings at once left a Mac's eight a spare pair; the queue's sixteen (PingSlots) took them all for the
 * length of a ping run. Each such call gets a thread of its own here.
 */
enum OwnThread {
    static func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: work()) }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}
