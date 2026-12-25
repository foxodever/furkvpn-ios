import Foundation

/**
 * Waits until something that comes and goes has gone: [busy] is looked at every [every] seconds, and two quiet
 * looks in a row are the end of the wait — one quiet look may be the gap between a sheet that has left and the
 * one that leaves right after it. The first look comes after a pause too: what the caller's own step set
 * moving has not started yet. After [most] looks it returns whatever [busy] says.
 */
@MainActor
func waitUntilSettled(every: TimeInterval = 0.05, most: Int = 60, busy: @MainActor () -> Bool) async {
    var quiet = 0, looks = 0
    while quiet < 2, looks < most {
        try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
        quiet = busy() ? 0 : quiet + 1
        looks += 1
    }
}
