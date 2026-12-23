import SwiftUI
import UIKit

/// Native share/save sheet for a temporary original copy. The parent removes
/// only the staged temporary copy when the sheet completes or dismisses.
struct OriginalFileShareView: UIViewControllerRepresentable {
    let fileURL: URL
    var onFailure: (() -> Void)? = nil
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: [fileURL],
            applicationActivities: nil
        )
        controller.completionWithItemsHandler = { _, _, _, error in
            if error != nil, let onFailure {
                onFailure()
            } else {
                onDismiss()
            }
        }
        return controller
    }

    func updateUIViewController(
        _ controller: UIActivityViewController,
        context: Context
    ) {}
}
