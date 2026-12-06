// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Contacts
import Observation
import ZirbeCore
import ZirbeTrust

@MainActor
@Observable
final class ContactsAddressBook: AddressBook {
    private(set) var people: [TrustPerson] = []

    func load() async {
        guard !DemoMode.isActive else { return }
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized || status == .limited else { return }
        people = await Task.detached(priority: .utility) { Self.read() }.value
    }

    nonisolated private static func read() -> [TrustPerson] {
        let keys = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        var people: [TrustPerson] = []
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let name = CNContactFormatter.string(from: contact, style: .fullName)
            for email in contact.emailAddresses {
                people.append(TrustPerson(address: email.value as String, name: name?.isEmpty == false ? name : nil))
            }
        }
        return people
    }
}
