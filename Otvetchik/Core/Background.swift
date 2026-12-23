import AVFoundation
import BackgroundTasks
import Foundation
import Observation

/// «Работать в фоне»: беззвучный звук держит приложение запущенным, и Long Poll продолжает
/// получать сообщения при свёрнутом приложении. Push-уведомления (APNs) переподписанной сборке
/// недоступны, поэтому без этого уведомления приходили бы только при открытом приложении.
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()

    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                if raw == AVAudioSession.InterruptionType.ended.rawValue { KeepAlive.shared.update() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                KeepAlive.shared.player = nil
                KeepAlive.shared.update()
            }
        })
    }

    var isRunning: Bool { player?.isPlaying == true }

    func update() {
        if Prefs.keepAlive && AppModel.shared.isLoggedIn { start() } else { stop() }
    }

    private func start() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if player == nil {
                let p = try AVAudioPlayer(data: Self.silence(seconds: 2))
                p.numberOfLoops = -1
                p.volume = 0
                p.prepareToPlay()
                player = p
            }
            if player?.isPlaying != true { player?.play() }
        } catch {
            player = nil
        }
    }

    private func stop() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        if VoicePlayer.shared.playingURL == nil {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// WAV: 8 кГц, 16 бит, моно, тишина.
    static func silence(seconds: Int) -> Data {
        let rate: UInt32 = 8000
        let size = UInt32(seconds) * rate * 2
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + size); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(size)
        d.append(Data(count: Int(size)))
        return d
    }
}

/// Проверка раз в 15+ минут (когда разрешит iOS), если приложение всё-таки выгружено.
enum BackgroundRefresh {
    static let identifier = "com.furryllc.otvetchik.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            schedule()
            let work = Task { @MainActor in
                await AppModel.shared.backgroundCheck()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Голосовые сообщения.
@MainActor @Observable
final class VoicePlayer {
    static let shared = VoicePlayer()

    private(set) var playingURL: URL?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    private init() {}

    func toggle(_ url: URL) {
        if playingURL == url {
            player?.pause()
            playingURL = nil
            return
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        let item = AVPlayerItem(url: url)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            Task { @MainActor in VoicePlayer.shared.playingURL = nil }
        }
        let p = AVPlayer(playerItem: item)
        player = p
        playingURL = url
        p.play()
    }
}
