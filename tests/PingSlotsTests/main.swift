import Foundation

// The tests of PingSlots (FurkVPN/PingSlots.swift): the ones of Android's PingSlotsTest.kt and two more.
// The project has no test target; this is a program built with the class's own file, on a Mac or in the
// Swift image for Linux, from the repository's folder:
//
//     swiftc -swift-version 5 FurkVPN/PingSlots.swift tests/PingSlotsTests/main.swift -o /tmp/pingslots && /tmp/pingslots
//     docker run --rm -v "$PWD":/src:ro -w /src swift:6.1 bash -c \
//         'swiftc -swift-version 5 FurkVPN/PingSlots.swift tests/PingSlotsTests/main.swift -o /tmp/t && /tmp/t'
//
// It prints PASS or FAIL for each and ends with 1 when one failed.

let ms: UInt64 = 1_000_000

@MainActor func now() -> Int { Int(DispatchTime.now().uptimeNanoseconds / ms) }
func sleep(_ n: UInt64) async { try? await Task.sleep(nanoseconds: n * ms) }
/** A measurement: the core can't be interrupted, so it goes on in a cancelled task too. */
func measurement(_ n: UInt64) async { await Task.detached { try? await Task.sleep(nanoseconds: n * ms) }.value }

@MainActor enum Report { static var failures = 0 }
@MainActor func check(_ ok: Bool, _ name: String, _ what: @autoclosure () -> String) {
    if ok { print("PASS \(name)") } else { Report.failures += 1; print("FAIL \(name): \(what())") }
}
@MainActor func free(_ slots: PingSlots, _ name: String) {
    check(slots.starting == 0 && slots.waiting == 0, name + " (no place left taken)",
          "starting \(slots.starting), waiting \(slots.waiting)")
}

/** The complaint: servers that answer at once waited behind the ones that never do. */
@MainActor func aServerThatAnswersDoesNotWaitBehindBlockedOnes() async {
    let slots = PingSlots(starts: 2, startNs: 40 * ms)
    let started = now()
    let blocked = (0..<2).map { _ in Task { await slots.run(waits: 2) { await measurement(600) } } }
    await sleep(5)
    var began = 0
    await slots.run(waits: 2) { began = now() - started }
    check((30...300).contains(began), #function, "began after \(began) ms")
    for t in blocked { await t.value }
    free(slots, #function)
}

@MainActor func noMorePingsAtOnceThanThereArePlaces() async {
    let slots = PingSlots(starts: 2, startNs: 20 * ms)
    var running = 0, most = 0
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<12 {
            group.addTask { @MainActor in
                await slots.run(waits: 3) {
                    running += 1
                    most = max(most, running)
                    await measurement(150)
                    running -= 1
                }
            }
        }
    }
    check(most == 5, #function, "\(most) at once, the places are 2 + 3")
    free(slots, #function)
}

/** No place left to wait: a slow ping holds up the queue, as it did before. */
@MainActor func withEveryPlaceToWaitTakenASlowPingKeepsItsPlace() async {
    let slots = PingSlots(starts: 1, startNs: 20 * ms)
    let started = now()
    let first = Task { await slots.run(waits: 1) { await measurement(300) } }
    await sleep(5)
    let second = Task { await slots.run(waits: 1) { await measurement(300) } }
    await sleep(5)
    var began = 0
    await slots.run(waits: 1) { began = now() - started }
    check(began >= 280, #function, "began after \(began) ms")
    await first.value
    await second.value
    free(slots, #function)
}

/** Pressed again: the old run's pings go on, and the new run doesn't wait for the blocked ones. */
@MainActor func aCancelledRunsPingStillStepsAside() async {
    let slots = PingSlots(starts: 1, startNs: 40 * ms)
    let started = now()
    let old = Task { await slots.run(waits: 1) { await measurement(500) } }
    await sleep(10)
    old.cancel()
    var began = 0
    await slots.run(waits: 1) { began = now() - started }
    check((30...300).contains(began), #function, "began after \(began) ms")
    await old.value
    free(slots, #function)
}

/** The numbers of two callers (pings past the tunnel and through its bridge) count the same places. */
@MainActor func aCallerThatAllowsFewerWaitsStepsAsideLess() async {
    let slots = PingSlots(starts: 1, startNs: 20 * ms)
    let started = now()
    // Two that may wait among four, then one that may wait only among one: it keeps the start.
    let wide = (0..<2).map { _ in Task { await slots.run(waits: 4) { await measurement(400) } } }
    await sleep(60)
    let narrow = Task { await slots.run(waits: 1) { await measurement(200) } }
    await sleep(5)
    var began = 0
    await slots.run(waits: 4) { began = now() - started }
    // The narrow one began at about 40 ms (the second wide one stepped aside) and held the start for 200.
    check((220...400).contains(began), #function, "began after \(began) ms")
    for t in wide { await t.value }
    await narrow.value
    free(slots, #function)
}

/** Measurements that end right when they would step aside leave nothing taken. */
@MainActor func endingAtTheStepAsideLeavesNothingTaken() async {
    let slots = PingSlots(starts: 3, startNs: 10 * ms)
    var done = 0
    await withTaskGroup(of: Void.self) { group in
        for n in 0..<300 {
            group.addTask { @MainActor in
                // Around the 10 ms of the step aside, on both sides of it.
                await slots.run(waits: 4) { await measurement(UInt64(7 + n % 7)) }
                done += 1
            }
        }
    }
    check(done == 300, #function, "\(done) of 300 ended")
    free(slots, #function)
}

await aServerThatAnswersDoesNotWaitBehindBlockedOnes()
await noMorePingsAtOnceThanThereArePlaces()
await withEveryPlaceToWaitTakenASlowPingKeepsItsPlace()
await aCancelledRunsPingStillStepsAside()
await aCallerThatAllowsFewerWaitsStepsAsideLess()
await endingAtTheStepAsideLeavesNothingTaken()
let failed = Report.failures
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
