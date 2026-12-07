import UIKit

final class CatalogBackgroundDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        CatalogMediaTransfer.shared.handleBackgroundEvents(identifier: identifier, completionHandler: completionHandler)
    }
}
