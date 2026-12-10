// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation

/// A list of senders, domains or sites kept as one line per entry so it can
/// live in a single stored setting.
public enum SenderList {
    public static func entries(_ stored: String) -> [String] {
        stored.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }
}
