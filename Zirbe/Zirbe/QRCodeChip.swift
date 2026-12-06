// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import UIKit
import ZirbeTrust

struct QRCodeChip: View {
    let chip: QRChip
    let hint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\u{29C9} \(chip.text)")
                .font(.subheadline)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(chip.opensAtOnce ? Color.primary : Self.warning)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.separator), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("QR code link to \(chip.text)")
        .accessibilityHint(hint)
    }

    private static let warning = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0x6B / 255, blue: 0x6B / 255, alpha: 1)
            : UIColor(red: 0xC6 / 255, green: 0x28 / 255, blue: 0x28 / 255, alpha: 1)
    })
}

struct QRCodeChips: View {
    let links: [String]
    let chip: (String) -> QRChip?
    let hint: String
    let onLink: (String, QRChip) -> Void

    var body: some View {
        ForEach(links, id: \.self) { link in
            if let made = chip(link) {
                QRCodeChip(chip: made, hint: hint) { onLink(link, made) }
            }
        }
    }
}
