// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import UIKit
import QuickLook
import ZirbeCore
import ZirbeTrust

struct QuickLookItem: Identifiable {
    let url: URL
    let title: String
    var warning: [String]?

    var id: URL { url }

    init(url: URL, attachment: MessageAttachment, risky verdict: AttachmentVerdict? = nil) {
        self.url = url
        title = Attachments.shownName(attachment.filename)
        warning = verdict.map(attachment.warning)
    }
}

extension View {
    func quickLook(_ item: Binding<QuickLookItem?>) -> some View {
        fullScreenCover(item: item) { value in
            QuickLookPreview(item: value) { item.wrappedValue = nil }
                .ignoresSafeArea()
        }
    }
}

struct QuickLookPreview: UIViewControllerRepresentable {
    let item: QuickLookItem
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator
        let done = UIBarButtonItem(barButtonSystemItem: .done, target: context.coordinator, action: #selector(Coordinator.done))
        guard let warning = item.warning else {
            preview.navigationItem.leftBarButtonItem = done
            return UINavigationController(rootViewController: preview)
        }
        let guarded = GuardedPreviewController(preview: preview, item: item, warning: warning)
        guarded.navigationItem.leftBarButtonItem = done
        return UINavigationController(rootViewController: guarded)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        private let parent: QuickLookPreview

        init(_ parent: QuickLookPreview) { self.parent = parent }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            PreviewItem(url: parent.item.url, title: parent.item.title)
        }

        @objc func done() { parent.onDismiss() }
    }
}

private final class PreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String) {
        previewItemURL = url
        previewItemTitle = title
    }
}

private final class GuardedPreviewController: UIViewController {
    private let preview: QLPreviewController
    private let item: QuickLookItem
    private let warning: [String]
    private var askedInDemo = false

    init(preview: QLPreviewController, item: QuickLookItem, warning: [String]) {
        self.preview = preview
        self.item = item
        self.warning = warning
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = item.title
        view.backgroundColor = .systemBackground
        addChild(preview)
        preview.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview.view)
        NSLayoutConstraint.activate([
            preview.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            preview.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            preview.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            preview.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        preview.didMove(toParent: self)
        let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(askToShare(_:)))
        share.accessibilityLabel = "Share"
        let save = UIBarButtonItem(image: UIImage(systemName: "folder"), style: .plain, target: self, action: #selector(askToSave(_:)))
        save.accessibilityLabel = "Save to Files"
        navigationItem.rightBarButtonItems = [share, save]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        func withoutDrags(_ view: UIView) {
            for case let drag as UIDragInteraction in view.interactions {
                drag.isEnabled = false
            }
            view.subviews.forEach(withoutDrags)
        }
        withoutDrags(preview.view)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if DemoMode.asksToShareAttachment, !askedInDemo, let share = navigationItem.rightBarButtonItems?.first {
            askedInDemo = true
            askToShare(share)
        }
    }

    @objc private func askToShare(_ sender: UIBarButtonItem) {
        ask("Share") { [weak self] in
            guard let self else { return }
            let activity = UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
            activity.popoverPresentationController?.sourceItem = sender
            present(activity, animated: true)
        }
    }

    @objc private func askToSave(_ sender: UIBarButtonItem) {
        ask("Save to Files") { [weak self] in
            guard let self else { return }
            let picker = UIDocumentPickerViewController(forExporting: [item.url], asCopy: true)
            present(picker, animated: true)
        }
    }

    private func ask(_ action: String, then go: @escaping () -> Void) {
        let alert = UIAlertController(title: item.title, message: warning.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in go() })
        let cancel = UIAlertAction(title: "Cancel", style: .cancel)
        alert.addAction(cancel)
        alert.preferredAction = cancel
        present(alert, animated: true)
    }
}
