import Foundation

// The tests of waitUntilSettled (FurkVPN/Settled.swift): how long an alert waits for the sheets on their way
// out. Like tests/PingSlotsTests: a program built with the file itself, on a Mac or in the Swift image for
// Linux, from the repository's folder:
//
//     swiftc -swift-version 5 FurkVPN/Settled.swift tests/SettledTests/main.swift -o /tmp/settled && /tmp/settled
//     docker run --rm -v "$PWD":/src:ro -w /src swift:6.1 bash -c \
//         'swiftc -swift-version 5 FurkVPN/Settled.swift tests/SettledTests/main.swift -o /tmp/t && /tmp/t'
//
// It prints PASS or FAIL for each and ends with 1 when one failed.

@MainActor enum Report { static var failures = 0 }
@MainActor func check(_ ok: Bool, _ name: String, _ what: @autoclosure () -> String) {
    if ok { print("PASS \(name) (\(what()))") } else { Report.failures += 1; print("FAIL \(name): \(what())") }
}

/** How many looks the wait took when the looks say [busy], one after another, and quiet after the last. */
@MainActor func looks(_ busy: [Bool], most: Int = 60) async -> Int {
    var taken = 0
    await waitUntilSettled(every: 0.001, most: most) {
        defer { taken += 1 }
        return taken < busy.count ? busy[taken] : false
    }
    return taken
}

@MainActor func run() async {
    var taken = await looks([])
    check(taken == 2, "nothing moves: two looks", "\(taken) looks")

    taken = await looks([true, true, true, true, true])
    check(taken == 7, "a sheet on its way out is waited for, and two looks more", "busy for 5 looks: \(taken) looks")

    taken = await looks([true, true, false, true, true])
    check(taken == 7, "one quiet look between two sheets is not the end", "busy, busy, quiet, busy, busy: \(taken) looks")

    taken = await looks([false, true])
    check(taken == 4, "nor is a quiet first look", "quiet, busy: \(taken) looks")

    taken = await looks(Array(repeating: true, count: 500), most: 60)
    check(taken == 60, "what never ends is not waited for for ever", "always busy: \(taken) looks")

    let started = DispatchTime.now()
    await waitUntilSettled(every: 0.05, most: 60) { false }
    let ms = Int((DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000)
    check(ms >= 100 && ms < 400, "the first look comes after a pause", "nothing moves, a look every 50 ms: \(ms) ms")

    exit(Report.failures == 0 ? 0 : 1)
}

Task { await run() }
dispatchMain()
