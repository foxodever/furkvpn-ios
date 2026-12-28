import Foundation

/**
 * Brings back something that got stuck, by tries that may or may not help. A sign that it may be stuck
 * ([noticed]) starts a round: [grace] is left for it to come back by itself, then the tries are made one after
 * another, each given [settle] to work. The round ends with the first try that helped, or when none is left,
 * and [told] hears how it went; a round where it came back by itself is told to nobody. After a round that
 * didn't help the next one waits [pause]: what is stuck for good is not tried for ever.
 *
 * All on one thread: [later] calls back on the thread of [noticed].
 */
final class Rescue {
    struct Try {
        let name: String
        /** Makes the try; false when it can't be made here, and then it isn't waited for. */
        let make: () -> Bool
    }

    /** How a round went: the tries that were made, in their order, and whether the last of them helped. */
    struct Outcome: Equatable {
        let made: [String]
        let helped: Bool

        /** For the screen of diagnostics: "Помогло: b. Не помогло: a." */
        var text: String {
            let failed = helped ? Array(made.dropLast()) : made
            var parts: [String] = []
            if helped, let last = made.last { parts.append("Помогло: \(last).") }
            if !failed.isEmpty { parts.append("Не помогло: \(failed.joined(separator: ", ")).") }
            if made.isEmpty { parts.append("Попробовать было нечем.") }
            return parts.joined(separator: " ")
        }
    }

    private let grace: TimeInterval
    private let settle: TimeInterval
    private let pause: TimeInterval
    private let stuck: () -> Bool
    private let tries: [Try]
    private let later: (TimeInterval, @escaping () -> Void) -> Void
    private let now: () -> Date
    private let told: (Outcome) -> Void
    /** A round is under way. */
    private var running = false
    /** When the last round ended without help; nil after one that helped. */
    private var failed: Date?

    init(grace: TimeInterval, settle: TimeInterval, pause: TimeInterval, stuck: @escaping () -> Bool, tries: [Try],
         later: @escaping (TimeInterval, @escaping () -> Void) -> Void, now: @escaping () -> Date,
         told: @escaping (Outcome) -> Void) {
        self.grace = grace
        self.settle = settle
        self.pause = pause
        self.stuck = stuck
        self.tries = tries
        self.later = later
        self.now = now
        self.told = told
    }

    /** A sign that it may be stuck. Cheap when it is not, and while a round is under way. */
    func noticed() {
        guard !running, stuck() else { return }
        if let failed = failed, now().timeIntervalSince(failed) < pause { return }
        running = true
        later(grace) { [self] in
            guard stuck() else {
                running = false
                return
            }
            attempt(0, made: [])
        }
    }

    private func attempt(_ index: Int, made: [String]) {
        guard index < tries.count else {
            running = false
            failed = now()
            told(Outcome(made: made, helped: false))
            return
        }
        let next = tries[index]
        guard next.make() else {
            attempt(index + 1, made: made)
            return
        }
        later(settle) { [self] in
            guard stuck() else {
                running = false
                failed = nil
                told(Outcome(made: made + [next.name], helped: true))
                return
            }
            attempt(index + 1, made: made + [next.name])
        }
    }
}
