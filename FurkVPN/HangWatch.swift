import Foundation

/**
 * Tells when a thread has stopped answering, and when it answers again. A thread of its own asks the watched
 * one, once a turn, to say it is there; [patience] turns without the answer are a hang ([stuck]), and four
 * times as many are told once more: the place it stands at then says whether it moved meanwhile. Turns, not
 * seconds: a process that iOS froze in the background, or a Mac asleep, is not hanging — its threads all stand
 * still together, and none of them counts.
 */
final class HangWatch {
    private let every: TimeInterval
    private let patience: Int
    private let ask: (@escaping () -> Void) -> Void
    private let stuck: (_ turns: Int) -> Void
    private let back: (_ turns: Int) -> Void
    private let lock = NSLock()
    /** An asking is out and not answered yet. */
    private var asked = false
    /** Turns that the asking that is out has waited. */
    private var turns = 0

    /**
     * [ask] hands a closure to the watched thread, which runs it when it gets to it. [stuck] is called on the
     * watching thread; [back] on the watched one, with the turns it was away for, after a hang only.
     */
    init(every: TimeInterval, patience: Int, ask: @escaping (@escaping () -> Void) -> Void,
         stuck: @escaping (_ turns: Int) -> Void, back: @escaping (_ turns: Int) -> Void) {
        self.every = every
        self.patience = patience
        self.ask = ask
        self.stuck = stuck
        self.back = back
    }

    func start() {
        let thread = Thread { [self] in
            while true {
                Thread.sleep(forTimeInterval: every)
                turn()
            }
        }
        thread.name = "com.furkvpn.hang-watch"
        // Below the main thread's: when the system holds the app back, this thread is held back first.
        thread.qualityOfService = .utility
        thread.start()
    }

    /** One turn of the watching thread. */
    func turn() {
        lock.lock()
        guard asked else {
            asked = true
            turns = 0
            lock.unlock()
            ask { [self] in
                lock.lock()
                let waited = turns
                asked = false
                lock.unlock()
                if waited >= patience { back(waited) }
            }
            return
        }
        turns += 1
        let waited = turns
        lock.unlock()
        if waited == patience || waited == patience * 4 { stuck(waited) }
    }
}

#if canImport(Darwin)
import Darwin

/**
 * The main thread's call stack, read from another thread the way crash reporters read it: the thread is
 * stopped, its registers are asked for, and the return addresses are followed down its stack.
 */
enum MainThreadStack {
    private static let depth = 48
    /** Where the registers are put: 29 general ones, then fp, lr, sp, pc (arm_thread_state64_t). */
    private static let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: 34)
    private static let frames = UnsafeMutablePointer<UInt>.allocate(capacity: depth)
    private static var thread: mach_port_t = 0
    private static var low: UInt = 0
    private static var high: UInt = 0

    /** Once, on the main thread. */
    static func prepare() {
        registers.initialize(repeating: 0, count: 34)
        frames.initialize(repeating: 0, count: depth)
        let me = pthread_self()
        high = UInt(bitPattern: pthread_get_stackaddr_np(me))
        low = high - UInt(pthread_get_stacksize_np(me))
        thread = mach_thread_self()
    }

    /** The addresses the main thread is at, the innermost first; none when they can't be read. Not on the main thread. */
    static func capture() -> [UInt] {
        #if arch(arm64)
        // Everything the read needs is at hand before the thread is stopped: while it stands, nothing here may
        // take a lock it could be holding (memory allocation above all).
        let thread = Self.thread, low = Self.low, high = Self.high, depth = Self.depth
        let registers = Self.registers, frames = Self.frames
        guard thread != 0, !Thread.isMainThread, thread_suspend(thread) == KERN_SUCCESS else { return [] }
        // 68 words of 32 bits, flavor 6: ARM_THREAD_STATE64.
        var count = mach_msg_type_number_t(68)
        let got = registers.withMemoryRebound(to: natural_t.self, capacity: 68) { thread_get_state(thread, 6, $0, &count) }
        var found = 0
        if got == KERN_SUCCESS {
            found = walk(pc: UInt(registers[32]), lr: UInt(registers[30]), fp: UInt(registers[29]),
                         low: low, high: high, into: frames, depth: depth)
        }
        thread_resume(thread)
        return (0..<found).map { frames[$0] }
        #else
        return []
        #endif
    }

    /** Follows the frame records ({the caller's record, the return address}) while they stay inside the stack. */
    @inline(never)
    private static func walk(pc: UInt, lr: UInt, fp: UInt, low: UInt, high: UInt,
                             into frames: UnsafeMutablePointer<UInt>, depth: Int) -> Int {
        var found = 0
        frames[found] = pc
        found += 1
        if lr != 0 {
            frames[found] = lr
            found += 1
        }
        var record = fp
        while found < depth, record >= low, record < high, high - record >= 16, record & 7 == 0,
              let words = UnsafePointer<UInt>(bitPattern: record) {
            let next = words[0], returns = words[1]
            if returns == 0 { break }
            frames[found] = returns
            found += 1
            // The caller's record is further up the stack; anything else is not a record.
            if next <= record { break }
            record = next
        }
        return found
    }

    /** One line an address: the binary, the offset in it, and the nearest name the system knows there. */
    static func describe(_ addresses: [UInt]) -> String {
        var lines: [String] = []
        for (index, raw) in addresses.enumerated() {
            // Without the signature bits a return address may carry.
            let address = raw & 0x0000_000F_FFFF_FFFF
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else {
                lines.append("\(index) 0x" + String(address, radix: 16))
                continue
            }
            let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } ?? "?"
            let base = UInt(bitPattern: info.dli_fbase)
            var line = "\(index) \(image) +\(address >= base ? address - base : 0)"
            if let name = info.dli_sname {
                let start = UInt(bitPattern: info.dli_saddr)
                line += " " + String(cString: name) + (address >= start ? " +\(address - start)" : "")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

/**
 * Settings → Диагностика → «Последнее зависание»: when the app stopped answering for three seconds or more,
 * where its main thread stood, and for how long. Kept in a file, written while the app still hangs: the
 * report of a hang that ended with the app closed is there at the next start.
 */
enum HangReport {
    private static let file: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("hang.txt")
    }()

    /** Seconds without an answer that are a hang. */
    private static let patience = 3
    private static let lock = NSLock()
    private static var text = ""
    private static var watch: HangWatch?

    /** The last hang, or nil when there has been none. */
    static var last: String? {
        guard let saved = try? String(contentsOf: file, encoding: .utf8), !saved.isEmpty else { return nil }
        return saved
    }

    /** Once, on the main thread, at the start of the app. Not in the App Store's version: it has no «Диагностика» to read it in. */
    static func start() {
        guard watch == nil, !Platform.fromAppStore else { return }
        MainThreadStack.prepare()
        // The file's place and what the report begins with are worked out now, not in the middle of a hang.
        _ = file
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let app = "сборка \(build), \(Platform.osName) \(Platform.osVersion)"
        let watch = HangWatch(every: 1, patience: patience, ask: { DispatchQueue.main.async(execute: $0) }, stuck: { turns in
            let stack = MainThreadStack.describe(MainThreadStack.capture())
            lock.lock()
            defer { lock.unlock() }
            if turns == patience { text = "\(stamp()), \(app)\n" }
            text += "Главный поток не отвечает \(turns) с:\n\(stack)\n"
            save(text + "Чем кончилось, не записано: приложение закрылось, не ответив.\n")
        }, back: { turns in
            lock.lock()
            defer { lock.unlock() }
            save(text + "Ответил через \(turns) с.\n")
        })
        self.watch = watch
        watch.start()
    }

    private static func stamp() -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format.string(from: Date())
    }

    private static func save(_ report: String) {
        try? report.write(to: file, atomically: true, encoding: .utf8)
    }
}
#endif
