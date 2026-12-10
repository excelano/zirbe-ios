// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class ImagesSettingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        suite = "ImagesSettingTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func settled(_ legacy: Bool?) -> String? {
        defaults.removePersistentDomain(forName: suite)
        defaults.set("shop.example", forKey: TrustListsStore.imageSendersKey)
        if let legacy {
            defaults.set(legacy, forKey: "settings.loadRemoteImages")
        }
        ImagesSetting.settle(in: defaults)
        XCTAssertNil(defaults.object(forKey: "settings.loadRemoteImages"))
        XCTAssertEqual(defaults.string(forKey: TrustListsStore.imageSendersKey), "shop.example")
        return defaults.string(forKey: ImagesSetting.key)
    }

    func testTheOldSwitchBecomesTheImagesSetting() {
        XCTAssertEqual(settled(true), ImagesFrom.always.rawValue)
        XCTAssertEqual(settled(false), ImagesFrom.never.rawValue)
        XCTAssertEqual(settled(nil), ImagesFrom.knownSenders.rawValue)
    }

    func testAChosenSettingIsKept() {
        defaults.set(ImagesFrom.never.rawValue, forKey: ImagesSetting.key)
        defaults.set(true, forKey: "settings.loadRemoteImages")
        ImagesSetting.settle(in: defaults)
        XCTAssertEqual(defaults.string(forKey: ImagesSetting.key), ImagesFrom.never.rawValue)
        XCTAssertNil(defaults.object(forKey: "settings.loadRemoteImages"))
    }
}
