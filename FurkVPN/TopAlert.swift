import UIKit

/**
 * An alert over whatever is on the screen, shown by UIKit itself.
 *
 * The app's alerts about a key («Отправить ключ на телевизор?», «Заменить ключ?», «Ключ не добавлен», «Найден
 * другой аккаунт») were SwiftUI's .alert, bound to one state in several places at once: the root screen and
 * every sheet that may be up when one is due (the settings, the two sheets of the account). So one piece of
 * news asked for two or three alerts, of which one at the most can come up, and where it comes up, and what
 * becomes of the others, was SwiftUI's to decide. Testers had the app end in UIKit while an alert was coming
 * up (+[UIAlertController _alertControllerContainedInViewController:]: the crash reports of 1.3.5 (22),
 * 1.3.6 (33) and (39)), or saw nothing after scanning a TV's code ("окно закрывается после скана"; «Не
 * подключается телевизор» since 1.3.5 (22)). Whether the several places are behind those reports is not known,
 * there was no phone to try it on; here there is one alert and one place for it, the controller that nothing is
 * presented over.
 */
@MainActor
enum TopAlert {
    /** A button of the alert. */
    struct Choice {
        let title: String
        let style: UIAlertAction.Style
        let action: () -> Void

        init(_ title: String, style: UIAlertAction.Style = .default, action: @escaping () -> Void = {}) {
            self.title = title
            self.style = style
            self.action = action
        }
    }

    /**
     * Shows the alert. False when it can't come up now: there is no window, another alert or a menu of choices
     * is up, or what is on top is on its way in or out. The one who asks tries again a moment later.
     */
    static func show(title: String, message: String, choices: [Choice]) -> Bool {
        guard let onTop = top, !(onTop is UIAlertController), !onTop.isBeingPresented, !onTop.isBeingDismissed else { return false }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for choice in choices {
            alert.addAction(UIAlertAction(title: choice.title, style: choice.style) { _ in choice.action() })
        }
        onTop.present(alert, animated: true)
        return true
    }

    /** The controller that nothing is presented over. */
    private static var top: UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first(where: { $0.rootViewController != nil })
        var controller = window?.rootViewController
        while let over = controller?.presentedViewController { controller = over }
        return controller
    }
}
