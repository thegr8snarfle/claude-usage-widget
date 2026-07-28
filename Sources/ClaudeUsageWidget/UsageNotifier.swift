import Foundation
import UserNotifications

/// Posts native macOS notifications for usage-limit crossings.
///
/// No-ops safely when there's no real app bundle (e.g. a bare `swift run` binary),
/// where `UNUserNotificationCenter.current()` has no bundle proxy and would crash —
/// in that case it just prints, so `swift run` / `--dump` keep working. Delivery
/// from a real `.app` additionally needs a code signature (ad-hoc is enough; see
/// `scripts/bundle-app.sh`).
@MainActor
final class UsageNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UsageNotifier()

    /// True only inside a real `.app` bundle, where UserNotifications is usable.
    static let isBundled: Bool =
        Bundle.main.bundleIdentifier != nil
        && Bundle.main.bundleURL.pathExtension == "app"

    private var authorized = false

    /// Ask for permission once and become the presentation delegate. Call at launch.
    func requestAuthorization() {
        guard Self.isBundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor in self?.authorized = granted }
        }
    }

    func post(title: String, body: String, identifier: String) {
        guard Self.isBundled else {
            print("🔔 [alert] \(title) — \(body)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // Unique id per fire so distinct crossings don't collapse into one banner.
        let request = UNNotificationRequest(
            identifier: "\(identifier)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // Show banners even though we're a menu-bar accessory app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
