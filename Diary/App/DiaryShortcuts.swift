import Observation
import UIKit

// The intent contains no diary data. Consume it exactly once, only in the
// foreground root that is allowed to write. Cold launch may precede that root.
@MainActor @Observable
final class DiaryShortcuts {
    enum Action: String, CaseIterable {
        case write = "diary.write"
        case search = "diary.search"
        case random = "diary.random"
    }
    static let shared = DiaryShortcuts()
    private(set) var pending: Action?

    @discardableResult
    func receive(_ type: String) -> Bool {
        guard let action = Action(rawValue: type) else { return false }
        pending = action
        return true
    }

    func take() -> Action? {
        defer { pending = nil }
        return pending
    }
}

final class DiaryApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { DiaryShortcuts.shared.receive(item.type) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = DiaryShortcutScene.self
        return configuration
    }
}

final class DiaryShortcutScene: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(DiaryShortcuts.shared.receive(shortcutItem.type))
    }
}
