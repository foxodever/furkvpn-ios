import UIKit
import UIKit.UIGestureRecognizerSubclass

/**
 * A Mac can leave the window of the iPad app "in the background" after a wake. Seen on macOS 27.3 with
 * 1.3.6 (41), in a tester's system log: when the display came on, UIKit's layer for the Mac wanted the whole app
 * in the background ("wantAppWideBG: 1 … isMachineAsleep: 1"), and from then on it only saved the requests to
 * bring the window forward ("Saving shadow state: FG+A") while the window was on the screen and took clicks.
 * SwiftUI doesn't update a scene in the background: the list scrolls and buttons show the press, but they do
 * nothing, sheets don't close, animations stand still, and only quitting the app helped. The main thread is
 * free all the while, so HangWatch sees no hang. The same is reported of other "Designed for iPad" apps
 * (developer.apple.com/forums/thread/779567).
 *
 * The sign is a click, or the pointer, in a window whose scene is in the background: nobody can click a window
 * that is hidden, minimised or behind a dark display. Then [rescue] makes its tries. Neither of them has been
 * seen to help yet — they follow from the log, not from a Mac at hand — so Settings → Диагностика → «Окно после
 * сна» tells how the last round went.
 */
@MainActor
enum BackgroundWindow {
    /** The windows that are watched already. */
    private static let windows = NSHashTable<UIWindow>.weakObjects()
    private static let pointer = PointerSeen()
    /** The scene of the window that took the last click or pointer move while in the background. */
    private static weak var scene: UIWindowScene?

    private static let rescue = Rescue(
        // A second for the window to come forward by itself: after an ordinary wake it does, a moment later
        // than the first move of the pointer may come.
        grace: 1, settle: 1, pause: 30,
        stuck: { scene?.activationState == .background },
        tries: tries,
        later: { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) },
        now: { Date() },
        told: { outcome in
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd HH:mm:ss"
            Store.stuckWindow = "\(format.string(from: Date())): окно осталось «в фоне» после пробуждения. \(outcome.text)"
        })

    private static var tries: [Rescue.Try] {
        let forward = Rescue.Try(name: "запрос вывести окно вперёд") { askForward() }
        #if PURCHASES
        return [forward]
        #else
        return [Rescue.Try(name: "сигнал о пробуждении Mac") { sayAwake() }, forward]
        #endif
    }

    /** When the window is there, and again for a new one: from then on its clicks and the pointer over it are seen. */
    static func watch() {
        guard Platform.isMac else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where !windows.contains(window) {
                windows.add(window)
                let touch = TouchSeen(target: nil, action: nil)
                touch.cancelsTouchesInView = false
                touch.delaysTouchesBegan = false
                touch.delaysTouchesEnded = false
                window.addGestureRecognizer(touch)
                let hover = UIHoverGestureRecognizer(target: pointer, action: #selector(PointerSeen.moved(_:)))
                hover.cancelsTouchesInView = false
                window.addGestureRecognizer(hover)
            }
        }
    }

    /** "активно", "в фоне": the state of the app's window now, for the screen of diagnostics. */
    static var state: String {
        let states = windows.allObjects.compactMap { $0.windowScene?.activationState }
        guard let state = states.first else { return "окна нет" }
        switch state {
        case .foregroundActive: return "активно"
        case .foregroundInactive: return "на экране, неактивно"
        case .background: return "в фоне"
        case .unattached: return "не подключено"
        @unknown default: return "неизвестно"
        }
    }

    fileprivate static func input(in window: UIWindow?) {
        guard let found = window?.windowScene, found.activationState == .background else { return }
        scene = found
        rescue.noticed()
    }

    #if !PURCHASES
    /**
     * Not in the build for the App Store (PURCHASES): it reaches AppKit by the names of its classes, and an app
     * for iOS may use public interfaces only.
     *
     * Says what AppKit says itself after a wake. "isMachineAsleep" stands beside "areDisplaysAsleep" and
     * "inactiveLoginSession" in the log, and those are NSWorkspace's three pairs of notices; if the wake's one
     * was missed, this is it. False when the process has no AppKit (an iPhone, an iPad).
     */
    private static func sayAwake() -> Bool {
        guard let workspace = NSClassFromString("NSWorkspace")?.value(forKeyPath: "sharedWorkspace") as? NSObject,
              let notices = workspace.value(forKey: "notificationCenter") as? NotificationCenter else { return false }
        notices.post(name: Notification.Name("NSWorkspaceDidWakeNotification"), object: workspace)
        return true
    }
    #endif

    /** Asks UIKit for the window again, as a click on the app's icon does. */
    private static func askForward() -> Bool {
        guard let scene = scene else { return false }
        UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil, errorHandler: nil)
        return true
    }
}

/** Sees every touch that begins in its window and takes none of them: it fails at once. */
private final class TouchSeen: UIGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        BackgroundWindow.input(in: view as? UIWindow)
        state = .failed
    }
}

/** The target of the pointer's recogniser. */
@MainActor
private final class PointerSeen: NSObject {
    @objc func moved(_ recognizer: UIHoverGestureRecognizer) {
        BackgroundWindow.input(in: recognizer.view as? UIWindow)
    }
}
