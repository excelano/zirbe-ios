// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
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
                .foregroundStyle(chip.opensAtOnce ? Color.primary : Color.zirbeWarning)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.separator), lineWidth: 0.5))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("QR code link to \(chip.text)")
        .accessibilityHint(hint)
    }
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
