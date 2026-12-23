import SwiftUI
import UserNotifications

@main
struct OtvetchikApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared
    @State private var templates = TemplateStore.shared
    @State private var voice = VoicePlayer.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(templates)
                .environment(voice)
                .onOpenURL { model.open(url: $0) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    private let notifications = NotificationDelegate()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        URLCache.shared = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        UNUserNotificationCenter.current().delegate = notifications
        BackgroundRefresh.register()
        return true
    }
}

/// Колбэки уведомлений приходят не на главном потоке — переходим на него сами.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let peer = notification.request.content.userInfo["peer_id"] as? Int
        Task { @MainActor in
            let model = AppModel.shared
            // Открытый на экране диалог не дублируем баннером.
            if let peer, model.openPeerId == peer, model.isActive {
                completionHandler([])
            } else {
                completionHandler([.banner, .list, .sound])
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let peer = info["peer_id"] as? Int
        let firstName = info["first_name"] as? String
        let action = response.actionIdentifier
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        Task { @MainActor in
            await AppModel.shared.handleNotification(action: action, peer: peer, firstName: firstName, typed: typed)
            completionHandler()
        }
    }
}
