import UIKit

/// The package replaced or removed the running copy (`ExecutableWatch`): old
/// code, against a daemon the package's postinst has already restarted. The
/// watch cannot tell an update from a removal, so the wording covers both.
@MainActor
final class UpdateNotice {
    static let shared = UpdateNotice()

    private var isPending = false

    private init() {}

    func startWatching() {
        ExecutableWatch.start { [weak self] in
            self?.isPending = true
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let window = scenes.first { $0.activationState == .foregroundActive }?.windows.first(where: \.isKeyWindow)
            self?.presentIfPending(in: window)
        }
    }

    func presentIfPending(in window: UIWindow?) {
        guard isPending, var presenter = window?.rootViewController else { return }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        isPending = false
        let alert = UIAlertController(
            title: String(localized: "Xrash Was Updated or Removed"),
            message: String(localized: "This copy of Xrash is no longer installed. Quit and open Xrash again."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Later"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Quit"), style: .default) { _ in
            QuietExit.run()
        })
        presenter.present(alert, animated: true)
    }
}
