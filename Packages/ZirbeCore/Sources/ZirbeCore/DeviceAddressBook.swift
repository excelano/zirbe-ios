// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Observation
import ZirbeTrust

public enum ContactAccess: Sendable {
    case none, limited, full
}

public protocol ContactReader: Sendable {
    var access: ContactAccess { get }
    func read() -> [TrustPerson]
}

@MainActor
@Observable
public final class DeviceAddressBook: AddressBook {
    public private(set) var people: [TrustPerson] = []
    public private(set) var hasRead: Bool

    @ObservationIgnored private let reader: any ContactReader
    @ObservationIgnored private var readWith = ContactAccess.none
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var again = false

    public init(reader: any ContactReader) {
        self.reader = reader
        hasRead = reader.access == .none || DemoMode.isActive
    }

    public func readIfAccessChanged() {
        if reader.access != readWith {
            reread()
        }
    }

    public func reread() {
        guard !DemoMode.isActive else {
            hasRead = true
            return
        }
        guard reading == nil else {
            again = true
            return
        }
        reading = Task { [weak self] in
            guard let self else { return }
            repeat {
                again = false
                await read()
            } while again
            reading = nil
        }
    }

    var isSettled: Bool {
        reading == nil
    }

    private func read() async {
        let reader = reader
        readWith = reader.access
        let read = readWith == .none ? [] : await Task.detached(priority: .utility) { reader.read() }.value
        let same = read.elementsEqual(people) { $0.address == $1.address && $0.name == $1.name }
        if !same {
            people = read
        }
        hasRead = true
    }
}
