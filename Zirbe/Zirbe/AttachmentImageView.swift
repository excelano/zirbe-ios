// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// An image attachment shown inline in its bubble, the way a photo reads in a
// chat rather than as a filename to tap. It loads the bytes through the model
// (cache first, then a fetch), downsamples to a thumbnail for display, and opens
// the full-resolution image in QuickLook on tap. If the bytes can't be had (a
// purely local attachment never cached, or a failed fetch) it falls back to the
// plain chip so the file is still named and reachable.

import SwiftUI
import ImageIO
import QuickLook
import UIKit
import ZirbeCore
import ZirbeTrust

struct InlineAttachmentImage: View {
    let model: InboxModel
    let message: Message
    let index: Int
    let isOwn: Bool
    let qrChip: (String) -> QRChip?
    let onQRLink: (String) -> Void

    /// The downsampled image for display; nil until loaded.
    @State private var thumbnail: UIImage?
    /// Set once a load fails, switching to the chip fallback.
    @State private var failed = false
    @State private var preview: QuickLookItem?
    @Environment(AttachmentVerdicts.self) private var verdicts
    @State private var codes: [String] = []

    private var attachment: MessageAttachment { message.attachments[index] }

    private let maxWidth: CGFloat = 240
    private let maxHeight: CGFloat = 320

    var body: some View {
        Group {
            if let thumbnail {
                VStack(alignment: .leading, spacing: 6) {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onTapGesture(perform: openFull)
                        .accessibilityLabel("Image, \(Attachments.shownName(attachment.filename))")
                        .accessibilityAddTraits(.isButton)
                    QRCodeChips(links: codes, chip: qrChip, hint: "A web address read from a QR code in this image") { link in
                        onQRLink(link)
                    }
                }
            } else if failed {
                AttachmentChip(model: model, message: message, index: index, isOwn: isOwn)
            } else {
                placeholder
            }
        }
        .task { await load() }
        .quickLook($preview)
    }

    /// A sized stand-in while the bytes load, tinted to sit on its bubble.
    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(isOwn ? AnyShapeStyle(Color.white.opacity(0.18)) : AnyShapeStyle(Color(.tertiarySystemFill)))
            .frame(width: 180, height: 130)
            .overlay { ProgressView() }
    }

    /// Load the bytes (cache or fetch) and downsample to a display thumbnail. A
    /// missing or undecodable image drops to the chip fallback.
    private func load() async {
        guard thumbnail == nil, !failed else { return }
        guard let data = await model.cachedAttachmentData(messageID: message.id, attachment: attachment) else {
            failed = true
            return
        }
        guard await isOrdinary(data) else { return }
        let image = await Task.detached(priority: .userInitiated) {
            ImageDownsampler.thumbnail(from: data, maxPixelSize: 700)
        }.value
        if let image {
            thumbnail = image
            codes = await QRReader.links(in: data)
        } else {
            failed = true
        }
    }

    private func isOrdinary(_ data: Data) async -> Bool {
        await verdicts.judged(data, account: model.account.id, message: message, index: index).group == .ordinary
    }

    private func openFull() {
        let attachment = attachment
        let messageID = message.id
        Task {
            guard let data = await model.cachedAttachmentData(messageID: messageID, attachment: attachment),
                  await isOrdinary(data),
                  let url = await Task.detached(priority: .userInitiated, operation: {
                      AttachmentCache.save(data, messageID: messageID, filename: attachment.filename, mimeType: attachment.mimeType)
                  }).value else { return }
            preview = QuickLookItem(url: url, attachment: attachment)
        }
    }
}

/// Downsamples encoded image bytes to a thumbnail at a bounded pixel size, via
/// ImageIO so a large photo never fully decodes into memory just to be shown
/// small. Honors the image's orientation.
enum ImageDownsampler {
    nonisolated static func thumbnail(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
