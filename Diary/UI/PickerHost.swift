import UIKit

/// The presenting controller can be an ancestor of a SwiftUI bridge.
/// Keep ownership of just our picker through the end of its dismissal.
@MainActor
class PickerHost: UIViewController {
    private(set) var active: UIViewController?

    func show(_ picker: UIViewController, rejected: @escaping () -> Void, opened: @escaping () -> Void) {
        guard active == nil else { return }
        active = picker
        var parent: UIViewController? = self
        while let controller = parent, controller.presentedViewController == nil, !controller.isBeingDismissed {
            parent = controller.parent
        }
        guard parent == nil, viewIfLoaded?.window != nil else {
            // A refused presentation gets no delegate callback. Leave the
            // representable update before resetting the SwiftUI binding.
            Task { @MainActor [weak self] in
                if self?.active === picker { rejected() }
            }
            return
        }
        // System pickers can establish presentingViewController asynchronously.
        // An empty relationship at return from present() is not a refusal.
        present(picker, animated: true) { [weak self] in
            guard self?.active === picker else {
                // The scene may have locked while the system was presenting.
                if picker.presentingViewController != nil, !picker.isBeingDismissed {
                    picker.dismiss(animated: false)
                }
                return
            }
            opened()
        }
    }

    func releasePicker(dismissing: Bool) {
        guard let picker = active else { return }
        active = nil
        picker.presentationController?.delegate = nil
        guard dismissing, !picker.isBeingDismissed, !picker.isBeingPresented,
              picker.presentingViewController != nil else { return }
        picker.dismiss(animated: false)
    }
}
