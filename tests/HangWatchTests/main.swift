import Foundation

// The tests of HangWatch (FurkVPN/HangWatch.swift): when a thread that stopped answering is told as stuck, and
// what is said when it answers again. Like tests/PingSlotsTests: a program built with the file itself, on a Mac
// or in the Swift image for Linux, from the repository's folder (reading the main thread's stack is Apple's
// only and is not built there):
//
//     swiftc -swift-version 5 FurkVPN/HangWatch.swift tests/HangWatchTests/main.swift -o /tmp/hangwatch && /tmp/hangwatch
//     docker run --rm -v "$PWD":/src:ro -w /src swift:6.1 bash -c \
//         'swiftc -swift-version 5 FurkVPN/HangWatch.swift tests/HangWatchTests/main.swift -o /tmp/t && /tmp/t'
//
// It prints PASS or FAIL for each and ends with 1 when one failed.

var failures = 0
func check(_ ok: Bool, _ name: String, _ what: @autoclosure () -> String) {
    if ok { print("PASS \(name) (\(what()))") } else { failures += 1; print("FAIL \(name): \(what())") }
}

/** A watched thread that answers when the test says so, and what the watch said about it. */
final class Watched {
    var answers: [() -> Void] = []
    var stuck: [Int] = []
    var back: [Int] = []
    /** With [answering], it answers every asking at once. */
    var answering = false

    lazy var watch = HangWatch(every: 0.01, patience: 3, ask: { [unowned self] answer in
        if self.answering { answer() } else { self.answers.append(answer) }
    }, stuck: { [unowned self] in self.stuck.append($0) }, back: { [unowned self] in self.back.append($0) })

    func turns(_ count: Int) { for _ in 0..<count { watch.turn() } }

    func answer() {
        let waiting = answers
        answers = []
        waiting.forEach { $0() }
    }
}

func aThreadThatAnswersIsNotStuck() {
    let watched = Watched()
    watched.answering = true
    watched.turns(40)
    check(watched.stuck.isEmpty && watched.back.isEmpty, "a thread that answers is not stuck",
          "40 turns: told stuck \(watched.stuck), back \(watched.back)")
}

func threeTurnsWithoutAnAnswerAreAHang() {
    let watched = Watched()
    // The first turn asks; the next ones wait.
    watched.turns(1 + 2)
    check(watched.stuck.isEmpty, "two turns without an answer are not a hang yet", "told stuck \(watched.stuck)")
    watched.turns(1)
    check(watched.stuck == [3], "three turns without an answer are a hang", "told stuck \(watched.stuck)")
    watched.turns(8)
    check(watched.stuck == [3], "a hang is not told again every turn", "after 11 turns: \(watched.stuck)")
    watched.turns(1)
    check(watched.stuck == [3, 12], "four times as long is told once more", "told stuck \(watched.stuck)")
    watched.turns(30)
    check(watched.stuck == [3, 12], "and then no more", "after 42 turns: \(watched.stuck)")
    check(watched.answers.count == 1, "one asking is out however long the hang", "\(watched.answers.count) askings")
}

func theAnswerAfterAHangSaysHowLongItWas() {
    let watched = Watched()
    watched.turns(1 + 5)
    watched.answer()
    check(watched.back == [5], "the answer after a hang says how long it was", "told back \(watched.back)")
    // Asked again from the next turn, and counted from nothing.
    watched.turns(1 + 2)
    check(watched.stuck == [3], "the next asking counts from nothing", "told stuck \(watched.stuck) after 2 more turns of waiting")
    watched.turns(1)
    check(watched.stuck == [3, 3], "and its hang is told as the first was", "told stuck \(watched.stuck)")
}

func anAnswerInTimeIsNotAHang() {
    let watched = Watched()
    watched.turns(1 + 2)
    watched.answer()
    watched.turns(1 + 2)
    watched.answer()
    check(watched.stuck.isEmpty && watched.back.isEmpty, "an answer in time is not a hang",
          "two askings answered after 2 turns each: stuck \(watched.stuck), back \(watched.back)")
}

/** The watch's own thread: a thread that doesn't answer is told within a few turns, one that does is not. */
func itsOwnThreadTakesTheTurns() {
    let lock = NSLock()
    var stuck: [Int] = [], back: [Int] = []
    var held: [() -> Void] = []
    var hold = true
    let watch = HangWatch(every: 0.02, patience: 3, ask: { answer in
        lock.lock()
        let holding = hold
        if holding { held.append(answer) }
        lock.unlock()
        if !holding { answer() }
    }, stuck: { turns in lock.lock(); stuck.append(turns); lock.unlock() },
       back: { turns in lock.lock(); back.append(turns); lock.unlock() })
    watch.start()
    Thread.sleep(forTimeInterval: 0.5)
    lock.lock()
    let told = stuck
    hold = false
    let waiting = held
    held = []
    lock.unlock()
    check(told == [3, 12], "its own thread takes the turns", "half a second of turns of 20 ms without an answer: told stuck \(told)")
    waiting.forEach { $0() }
    Thread.sleep(forTimeInterval: 0.5)
    lock.lock()
    let after = stuck, answered = back
    lock.unlock()
    check(answered.count == 1 && (answered.first ?? 0) >= 12, "the answer ends the hang", "told back \(answered)")
    check(after == told, "and an answering thread is left alone", "half a second more: told stuck \(after)")
}

aThreadThatAnswersIsNotStuck()
threeTurnsWithoutAnAnswerAreAHang()
theAnswerAfterAHangSaysHowLongItWas()
anAnswerInTimeIsNotAHang()
itsOwnThreadTakesTheTurns()
exit(failures == 0 ? 0 : 1)
