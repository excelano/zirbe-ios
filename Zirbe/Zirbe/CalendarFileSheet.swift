// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import UIKit
import ZirbeCore

struct CalendarFileSheet: UIViewRepresentable {
    let ics: String
    @Binding var isPresented: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onDismiss = { isPresented = false }
        guard isPresented, !coordinator.isPresenting else { return }
        guard let url = AttachmentCache.save(Data(ics.utf8), messageID: "invite", filename: "invite.ics", mimeType: "text/calendar") else {
            DispatchQueue.main.async { isPresented = false }
            return
        }
        let controller = UIDocumentInteractionController(url: url)
        controller.delegate = coordinator
        coordinator.controller = controller
        coordinator.isPresenting = true
        if !controller.presentOptionsMenu(from: view.bounds, in: view, animated: true) {
            DispatchQueue.main.async { coordinator.dismissed() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIDocumentInteractionControllerDelegate {
        var controller: UIDocumentInteractionController?
        var isPresenting = false
        var onDismiss: () -> Void = {}

        func dismissed() {
            isPresenting = false
            onDismiss()
        }

        func documentInteractionControllerDidDismissOptionsMenu(_ controller: UIDocumentInteractionController) {
            dismissed()
        }
    }
}
