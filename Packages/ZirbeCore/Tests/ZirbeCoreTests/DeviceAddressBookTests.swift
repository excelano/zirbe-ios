// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class FakeContacts: ContactReader, @unchecked Sendable {
    private let lock = NSLock()
    private var shared: [TrustPerson]
    private var granted: ContactAccess
    private var count = 0

    init(_ people: [TrustPerson] = [], access: ContactAccess = .full) {
        shared = people
        granted = access
    }

    var access: ContactAccess {
        get { lock.withLock { granted } }
        set { lock.withLock { granted = newValue } }
    }

    var people: [TrustPerson] {
        get { lock.withLock { shared } }
        set { lock.withLock { shared = newValue } }
    }

    var reads: Int {
        lock.withLock { count }
    }

    func read() -> [TrustPerson] {
        lock.withLock {
            count += 1
            return shared
        }
    }
}

@MainActor
final class DeviceAddressBookTests: XCTestCase {
    private let ana = TrustPerson(address: "ana.test@contoso.example", name: "Ana Test")
    private let ben = TrustPerson(address: "ben@contoso.example", name: "Ben")

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: DemoMode.userDefaultsKey)
    }

    private func settle(_ book: DeviceAddressBook) async {
        for _ in 0..<5000 where !book.isSettled {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(book.isSettled, "the address book did not settle")
    }

    private func addresses(_ book: DeviceAddressBook) -> [String] {
        book.people.map(\.address)
    }

    func testTheAddressBookIsReadWhenAccessIsGranted() async {
        let contacts = FakeContacts([ana])
        let book = DeviceAddressBook(reader: contacts)

        book.readIfAccessChanged()
        await settle(book)

        XCTAssertEqual(addresses(book), ["ana.test@contoso.example"])
        XCTAssertEqual(book.people.first?.name, "Ana Test")
        XCTAssertEqual(contacts.reads, 1)
    }

    func testNothingIsReadWithoutAccess() async {
        let contacts = FakeContacts([ana], access: .none)
        let book = DeviceAddressBook(reader: contacts)

        book.readIfAccessChanged()
        book.reread()
        await settle(book)

        XCTAssertEqual(contacts.reads, 0)
        XCTAssertTrue(book.people.isEmpty)
    }

    func testABookWithoutAccessCountsAsRead() {
        XCTAssertTrue(DeviceAddressBook(reader: FakeContacts([ana], access: .none)).hasRead)
    }

    func testABookWithAccessHasNotBeenReadUntilItIs() async {
        let book = DeviceAddressBook(reader: FakeContacts([ana]))
        XCTAssertFalse(book.hasRead)

        book.readIfAccessChanged()
        await settle(book)

        XCTAssertTrue(book.hasRead)
    }

    func testABookInDemoModeCountsAsRead() {
        UserDefaults.standard.set(true, forKey: DemoMode.userDefaultsKey)
        let book = DeviceAddressBook(reader: FakeContacts([ana]))
        book.reread()
        XCTAssertTrue(book.hasRead)
    }

    func testAChangeToTheContactsIsReadAgain() async {
        let contacts = FakeContacts([ana])
        let book = DeviceAddressBook(reader: contacts)
        book.readIfAccessChanged()
        await settle(book)

        contacts.people = [ana, ben]
        book.reread()
        await settle(book)

        XCTAssertEqual(addresses(book), ["ana.test@contoso.example", "ben@contoso.example"])
    }

    func testAccessGrantedLaterIsRead() async {
        let contacts = FakeContacts([ana], access: .none)
        let book = DeviceAddressBook(reader: contacts)
        book.readIfAccessChanged()
        await settle(book)

        contacts.access = .limited
        book.readIfAccessChanged()
        await settle(book)
        XCTAssertEqual(addresses(book), ["ana.test@contoso.example"])

        contacts.people = [ana, ben]
        contacts.access = .full
        book.readIfAccessChanged()
        await settle(book)
        XCTAssertEqual(addresses(book), ["ana.test@contoso.example", "ben@contoso.example"])
    }

    func testTheSameAccessIsNotReadAgain() async {
        let contacts = FakeContacts([ana])
        let book = DeviceAddressBook(reader: contacts)

        book.readIfAccessChanged()
        await settle(book)
        book.readIfAccessChanged()
        await settle(book)

        XCTAssertEqual(contacts.reads, 1)
    }

    func testChangesBeforeAReadAreReadOnce() async {
        let contacts = FakeContacts([ana])
        let book = DeviceAddressBook(reader: contacts)

        book.reread()
        book.reread()
        book.reread()
        await settle(book)

        XCTAssertEqual(contacts.reads, 1)
    }

    func testDemoModeNeverReadsTheAddressBook() async {
        UserDefaults.standard.set(true, forKey: DemoMode.userDefaultsKey)
        let contacts = FakeContacts([ana])
        let book = DeviceAddressBook(reader: contacts)

        book.readIfAccessChanged()
        book.reread()
        await settle(book)

        XCTAssertEqual(contacts.reads, 0)
        XCTAssertTrue(book.people.isEmpty)
    }

    func testTheTrustCenterNamesASenderFromTheAddressBook() async {
        let suite = "DeviceAddressBookTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let contacts = FakeContacts([TrustPerson(address: "Ana.Test@Contoso.Example", name: "Ana Test")])
        let book = DeviceAddressBook(reader: contacts)
        let center = TrustCenter(lists: TrustListsStore(defaults: defaults), book: book)
        XCTAssertNil(center.shownName("ana.test@contoso.example"))

        book.readIfAccessChanged()
        await settle(book)
        for _ in 0..<5000 where !center.isSettled || center.shownName("ana.test@contoso.example") == nil {
            try? await Task.sleep(for: .milliseconds(1))
        }

        XCTAssertEqual(center.shownName("ana.test@contoso.example"), "Ana Test")
    }
}
