// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A calendar time as the invitation wrote it: an exact instant, a whole day, or
// a wall-clock time with no zone that reads the same wherever it is shown.

import Foundation

public enum Moment: Sendable, Hashable, Codable {
    case at(Date)
    case day(DateComponents)
    case floating(DateComponents)

    public func resolved(in calendar: Calendar) -> Date? {
        switch self {
        case .at(let date): date
        case .day(let components), .floating(let components): calendar.date(from: components)
        }
    }
}
