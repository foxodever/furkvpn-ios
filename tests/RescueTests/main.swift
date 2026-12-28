import Foundation

// The tests of Rescue (FurkVPN/Rescue.swift): when the tries to bring a stuck window back are made, in what
// order, and what is told of them. Like tests/PingSlotsTests: a program built with the file itself, on a Mac or
// in the Swift image for Linux, from the repository's folder:
//
//     swiftc -swift-version 5 FurkVPN/Rescue.swift tests/RescueTests/main.swift -o /tmp/rescue && /tmp/rescue
//     docker run --rm -v "$PWD":/src:ro -w /src swift:6.1 bash -c \
//         'swiftc -swift-version 5 FurkVPN/Rescue.swift tests/RescueTests/main.swift -o /tmp/t && /tmp/t'
//
// It prints PASS or FAIL for each and ends with 1 when one failed.

var failures = 0
func check(_ ok: Bool, _ name: String, _ what: @autoclosure () -> String) {
    if ok { print("PASS \(name) (\(what()))") } else { failures += 1; print("FAIL \(name): \(what())") }
}

/** A stuck thing, a clock and the calls put off for later, all moved by hand. */
final class World {
    var stuck = false
    var clock = Date(timeIntervalSince1970: 1_000_000)
    /** The calls put off, with the delay each asked for. */
    var waiting: [(delay: TimeInterval, work: () -> Void)] = []
    var told: [Rescue.Outcome] = []
    /** The tries made, by name, in their order. */
    var made: [String] = []
    /** What each try does to the world; a try not named here does nothing. */
    var effect: [String: () -> Void] = [:]
    /** Tries that can't be made here. */
    var missing: Set<String> = []

    lazy var rescue = Rescue(
        grace: 1, settle: 2, pause: 30,
        stuck: { [unowned self] in stuck },
        tries: ["wake", "forward"].map { name in
            Rescue.Try(name: name) { [unowned self] in
                guard !missing.contains(name) else { return false }
                made.append(name)
                effect[name]?()
                return true
            }
        },
        later: { [unowned self] delay, work in waiting.append((delay, work)) },
        now: { [unowned self] in clock },
        told: { [unowned self] in told.append($0) })

    /** Runs the call that waits, as its delay has passed; false when none waits. */
    @discardableResult func pass() -> Bool {
        guard !waiting.isEmpty else { return false }
        let next = waiting.removeFirst()
        clock += next.delay
        next.work()
        return true
    }

    /** Lets everything that waits happen. */
    func settle() { while pass() {} }
}

do {
    let world = World()
    world.rescue.noticed()
    check(world.waiting.isEmpty && world.made.isEmpty, "a click in a window that is not stuck starts nothing",
          "\(world.waiting.count) calls put off, tries \(world.made)")
}

do {
    let world = World()
    world.stuck = true
    world.rescue.noticed()
    check(world.made.isEmpty && world.waiting.count == 1 && world.waiting[0].delay == 1,
          "a stuck window is first given its time to come back", "tries \(world.made), waits \(world.waiting.map(\.delay)) s")
    world.stuck = false
    world.settle()
    check(world.made.isEmpty && world.told.isEmpty, "one that came back by itself is not touched and not told of",
          "tries \(world.made), told \(world.told.count)")
    world.stuck = true
    world.rescue.noticed()
    check(world.waiting.count == 1, "and the next time it sticks a round starts again", "\(world.waiting.count) calls put off")
}

do {
    let world = World()
    world.stuck = true
    world.effect["wake"] = { world.stuck = false }
    world.rescue.noticed()
    world.pass()
    check(world.made == ["wake"] && world.waiting.first?.delay == 2 && world.told.isEmpty,
          "the first try is made after the grace and given its time", "tries \(world.made), waits \(world.waiting.map(\.delay)) s")
    world.settle()
    check(world.made == ["wake"] && world.told == [Rescue.Outcome(made: ["wake"], helped: true)],
          "a try that helped ends the round: the next one is not made", "tries \(world.made), told \(world.told)")
    check(world.told[0].text == "Помогло: wake.", "and is named", world.told[0].text)
    world.stuck = true
    world.effect["wake"] = nil
    world.rescue.noticed()
    check(world.waiting.count == 1, "after a round that helped the next one starts at once", "\(world.waiting.count) calls put off")
}

do {
    let world = World()
    world.stuck = true
    world.effect["forward"] = { world.stuck = false }
    world.rescue.noticed()
    world.settle()
    check(world.made == ["wake", "forward"] && world.told == [Rescue.Outcome(made: ["wake", "forward"], helped: true)],
          "a try that didn't help is followed by the next", "tries \(world.made), told \(world.told)")
    check(world.told[0].text == "Помогло: forward. Не помогло: wake.", "both are named", world.told[0].text)
}

do {
    let world = World()
    world.stuck = true
    world.missing = ["wake"]
    world.effect["forward"] = { world.stuck = false }
    world.rescue.noticed()
    world.pass()
    check(world.made == ["forward"], "a try that can't be made here is passed over without a wait", "tries \(world.made)")
    world.settle()
    check(world.told == [Rescue.Outcome(made: ["forward"], helped: true)], "and is not told of", "told \(world.told)")
}

do {
    let world = World()
    world.stuck = true
    world.rescue.noticed()
    world.rescue.noticed()
    check(world.waiting.count == 1, "signs during a round start no second one", "\(world.waiting.count) calls put off")
    world.pass()
    world.rescue.noticed()
    check(world.made == ["wake"], "nor do they repeat a try", "tries \(world.made)")
    world.settle()
    check(world.told == [Rescue.Outcome(made: ["wake", "forward"], helped: false)], "nothing helped: told so",
          "tries \(world.made), told \(world.told)")
    check(world.told[0].text == "Не помогло: wake, forward.", "with the tries named", world.told[0].text)

    world.clock += 29
    world.rescue.noticed()
    check(world.waiting.isEmpty, "what stays stuck is left alone for a while", "29 s later: \(world.waiting.count) calls put off")
    world.clock += 1
    world.rescue.noticed()
    check(world.waiting.count == 1, "and tried again after the pause", "30 s later: \(world.waiting.count) calls put off")
}

do {
    let world = World()
    world.stuck = true
    world.missing = ["wake", "forward"]
    world.rescue.noticed()
    world.settle()
    check(world.told == [Rescue.Outcome(made: [], helped: false)] && world.told[0].text == "Попробовать было нечем.",
          "with no try to make that is what is told", world.told.first?.text ?? "nothing told")
}

exit(failures == 0 ? 0 : 1)
