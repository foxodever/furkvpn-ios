import Foundation

// The tests of OwnThread (FurkVPN/OwnThread.swift). Like tests/PingSlotsTests: a program built with the
// file itself, on a Mac or in the Swift image for Linux, from the repository's folder. Its argument is how
// many calls wait at once: twice the processors unless given. A Mac's case is the ping queue's sixteen on
// eight processors (Foundation in a container still counts the machine's, hence the argument):
//
//     swiftc -swift-version 5 FurkVPN/OwnThread.swift tests/OwnThreadTests/main.swift -o /tmp/ownthread && /tmp/ownthread
//     docker run --rm --cpuset-cpus 0-7 -v "$PWD":/src:ro -w /src swift:6.1 bash -c \
//         'swiftc -swift-version 5 FurkVPN/OwnThread.swift tests/OwnThreadTests/main.swift -o /tmp/t && /tmp/t 16'
//
// It prints PASS or FAIL for each and ends with 1 when one failed.

/** More than the threads Swift has for tasks. */
let calls = CommandLine.arguments.dropFirst().first.flatMap { Int($0) } ?? 2 * ProcessInfo.processInfo.activeProcessorCount
/** How long each call waits, as a ping of a server that doesn't answer does. */
let wait = 1.0

func seconds(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
}

/** A call that keeps its thread while it waits, as the core's ping does. */
func waitOnThisThread() { Thread.sleep(forTimeInterval: wait) }

/** How long a task that has nothing to wait for takes to run now, in seconds. */
func aTaskRunsIn() async -> Double {
    let asked = DispatchTime.now()
    return await Task.detached(priority: .userInitiated) { seconds(since: asked) }.value
}

func ms(_ seconds: Double) -> Int { Int(seconds * 1000) }

@MainActor enum Report { static var failures = 0 }
@MainActor func check(_ ok: Bool, _ name: String, _ what: @autoclosure () -> String) {
    if ok { print("PASS \(name) (\(what()))") } else { Report.failures += 1; print("FAIL \(name): \(what())") }
}

/** The complaint's ground, and what tells that the next test can fail at all: waiting calls put into tasks leave none of Swift's threads. */
@MainActor func waitingCallsInTasksHoldEveryOtherTaskUp() async {
    let waiting = (0..<calls).map { _ in Task.detached(priority: .userInitiated) { waitOnThisThread() } }
    try? await Task.sleep(nanoseconds: 100_000_000)
    let ran = await aTaskRunsIn()
    for task in waiting { await task.value }
    check(ran > wait / 2, "waiting calls in tasks hold every other task up",
          "a task ran in \(ms(ran)) ms with \(calls) calls waiting; under \(ms(wait / 2)) means nothing to fix here, and the next test proves nothing")
}

@MainActor func waitingCallsOnThreadsOfTheirOwnHoldNoTaskUp() async {
    let started = DispatchTime.now()
    let waiting = (0..<calls).map { n in Task { await OwnThread.run { waitOnThisThread(); return n } } }
    try? await Task.sleep(nanoseconds: 100_000_000)
    let ran = await aTaskRunsIn()
    var answers: [Int] = []
    for task in waiting { answers.append(await task.value) }
    let took = seconds(since: started)
    check(ran < 0.25, "waiting calls on threads of their own hold no task up", "a task ran in \(ms(ran)) ms with \(calls) calls waiting")
    check(took < wait * 1.5, "they all wait at once", "\(calls) calls of \(ms(wait)) ms took \(ms(took)) ms")
    check(answers == Array(0..<calls), "each gives its own answer", "\(answers.count) answers")
}

await waitingCallsInTasksHoldEveryOtherTaskUp()
await waitingCallsOnThreadsOfTheirOwnHoldNoTaskUp()
exit(Report.failures == 0 ? 0 : 1)
