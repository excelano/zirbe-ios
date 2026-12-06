// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Combine
import Contacts
import ZirbeCore
import ZirbeTrust

nonisolated struct ContactsReader: ContactReader {
    @MainActor static let changes = NotificationCenter.default.publisher(for: .CNContactStoreDidChange)
        .merge(with: NotificationCenter.default.publisher(for: ContactsAuthorization.didGrant))
        .receive(on: RunLoop.main)

    var access: ContactAccess {
        ContactsAuthorization.access
    }

    func read() -> [TrustPerson] {
        let keys = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        var people: [TrustPerson] = []
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let name = CNContactFormatter.string(from: contact, style: .fullName)?.trimmingCharacters(in: .whitespacesAndNewlines)
            for email in contact.emailAddresses {
                let address = (email.value as String).trimmingCharacters(in: .whitespacesAndNewlines)
                if address.contains("@") {
                    people.append(TrustPerson(address: address, name: name?.isEmpty == false ? name : nil))
                }
            }
        }
        return people
    }
}
