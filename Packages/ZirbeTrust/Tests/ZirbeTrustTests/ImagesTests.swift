// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

final class ImagesTests: XCTestCase {
    private let recipient = Recipient(["sam@mail.example"])

    private func trust(_ lists: TrustLists, book: [String] = []) -> Trust {
        Trust(lists: lists, book: book.map { (address: $0, name: nil) }, accounts: [])
    }

    private func known(_ images: ImagesFrom, _ lists: TrustLists, book: [String] = [], sender: String = "news@shop.example", warnings: [SenderWarning]? = []) -> Bool {
        knownForImages(images, lists: lists, trust: trust(lists, book: book), sender: sender, warnings: warnings)
    }

    private func refusal(_ change: () throws(Broad) -> Void) -> Broad? {
        do {
            try change()
            return nil
        } catch {
            return error
        }
    }

    func testTheSettingIsReadFromItsOwnKeyOrFromTheOldSwitch() {
        XCTAssertEqual(ImagesFrom.stored(nil, loadedRemoteImages: nil), .knownSenders)
        XCTAssertEqual(ImagesFrom.stored(nil, loadedRemoteImages: true), .always)
        XCTAssertEqual(ImagesFrom.stored(nil, loadedRemoteImages: false), .never)
        XCTAssertEqual(ImagesFrom.stored("never", loadedRemoteImages: true), .never)
        XCTAssertEqual(ImagesFrom.stored("nonsense", loadedRemoteImages: true), .always)
        XCTAssertEqual(ImagesFrom.allCases.map(\.label), ["Never", "From Known Senders", "Always"])
    }

    func testAlwaysLoadsEveryMessage() {
        XCTAssertTrue(known(.always, TrustLists(), warnings: nil))
        XCTAssertTrue(known(.always, TrustLists(), warnings: [.fakeReply]))
    }

    func testAKnownSenderFavoriteOrContactVouchesUnderFromKnownSenders() {
        XCTAssertTrue(known(.knownSenders, TrustLists(knownSenders: [KnownSender(entry: "shop.example", name: nil)])))
        XCTAssertTrue(known(.knownSenders, TrustLists(favorites: ["news@shop.example"])))
        XCTAssertTrue(known(.knownSenders, TrustLists(), book: ["News@Shop.example"]))
        XCTAssertFalse(known(.knownSenders, TrustLists()))
    }

    func testAWarnedOrUnjudgedMessageIsNotKnownForImages() {
        let lists = TrustLists(knownSenders: [KnownSender(entry: "shop.example", name: nil)], imageSenders: ["shop.example"])
        XCTAssertFalse(known(.knownSenders, lists, warnings: [.fakeReply]))
        XCTAssertFalse(known(.knownSenders, lists, warnings: nil))
        XCTAssertFalse(known(.never, lists, warnings: [.fakeReply]))
    }

    func testAnImageSenderIsKnownForImagesUnderNeverButAKnownSenderIsNot() {
        XCTAssertTrue(known(.never, TrustLists(imageSenders: ["shop.example"])))
        XCTAssertTrue(known(.knownSenders, TrustLists(imageSenders: ["news@shop.example"])))
        XCTAssertFalse(known(.never, TrustLists(knownSenders: [KnownSender(entry: "shop.example", name: nil)])))
    }

    func testAnImageSenderTheRulesRefuseIsKeptButIgnored() {
        let lists = TrustLists(imageSenders: ["gmail.com"])
        XCTAssertFalse(known(.never, lists, sender: "anyone@gmail.com"))
        XCTAssertEqual(lists.imageSenders, ["gmail.com"])
    }

    func testANewImageSenderDomainIsRefusedAsKnownSendersRefuseIt() throws {
        var lists = TrustLists()
        XCTAssertEqual(refusal { () throws(Broad) in try lists.allowImages(from: "gmail.com") }, .freeMail)
        XCTAssertEqual(refusal { () throws(Broad) in try lists.allowImages(from: "co.uk") }, .publicSuffix)
        try lists.allowImages(from: " @Shop.example")
        try lists.allowImages(from: "friend@gmail.com")
        XCTAssertEqual(lists.imageSenders, ["friend@gmail.com", "shop.example"])
        XCTAssertTrue(lists.isImageSenderEntry("shop.example"))
        lists.stopImages(from: "@shop.example")
        XCTAssertEqual(lists.imageSenders, ["friend@gmail.com"])
    }

    func testAnImageSiteIsStoredAsTheSiteApprovedSitesWouldTake() throws {
        var lists = TrustLists()
        try lists.allowImages(fromSite: "https://img.Shop.example/banner.png")
        XCTAssertEqual(lists.imageSites, ["shop.example"])
        XCTAssertTrue(lists.isImageSiteEntry("cdn.shop.example"))
        XCTAssertEqual(refusal { () throws(Broad) in try lists.allowImages(fromSite: "co.uk") }, .publicSuffix)
        XCTAssertEqual(refusal { () throws(Broad) in try lists.allowImages(fromSite: "docs.google.com") }, .sharedHost)
        try lists.allowImages(fromSite: "someone.github.io")
        XCTAssertEqual(lists.imageSites, ["shop.example", "someone.github.io"])
        lists.stopImages(fromSite: "shop.example")
        XCTAssertEqual(lists.imageSites, ["someone.github.io"])
    }

    func testAnImageSiteMatchesItsSubdomainsAtALabelBoundary() {
        XCTAssertTrue(TrustLists.siteListed(["shop.example"], "img.shop.example"))
        XCTAssertTrue(TrustLists.siteListed(["shop.example"], "shop.example"))
        XCTAssertFalse(TrustLists.siteListed(["shop.example"], "badshop.example"))
        XCTAssertFalse(TrustLists.siteListed(["github.io"], "someone.github.io"))
    }

    func testTheButtonPressedDecidesBeforeTheSetting() {
        let lists = TrustLists(imageSites: ["cdn.example"])
        let trust = trust(lists)
        let policy = { (pressed: ImagesPressed, images: ImagesFrom) in
            ImagePolicy(images, lists: lists, trust: trust, sender: "a@b.example", warnings: [], recipient: self.recipient, pressed: pressed)
        }
        XCTAssertEqual(policy(.neither, .knownSenders), ImagePolicy(all: false, sites: ["cdn.example"], recipient: recipient))
        XCTAssertEqual(policy(.neither, .always), ImagePolicy(all: true, sites: ["cdn.example"], recipient: recipient))
        XCTAssertEqual(policy(.show, .never), ImagePolicy(all: true, sites: ["cdn.example"], recipient: recipient))
        XCTAssertEqual(policy(.hide, .always), ImagePolicy(all: false, sites: [], recipient: recipient))
    }

    func testATrackerIsLeftOutWhateverTheMessageAllows() {
        let all = ImagePolicy(all: true, sites: [], recipient: recipient)
        XCTAssertEqual(all.verdict(tag: "img", parts: [["width": "1", "height": "1"]], sources: ["https://shop.example/a.gif"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "img", parts: [["style": "display:none"]], sources: ["https://shop.example/a.gif"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "img", parts: [["hidden": ""]], sources: ["https://shop.example/a.gif"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "img", parts: [[:]], sources: ["https://ct.sendgrid.net/o.gif"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "img", parts: [[:]], sources: ["https://shop.example/a.png", "https://shop.example/o?u=sam@mail.example"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "img", parts: [[:]], sources: ["https://shop.example/a.png"]), .load)
    }

    func testAPictureIsATrackerWhenAnyOfItsPartsLooksLikeOne() {
        let all = ImagePolicy(all: true, sites: [], recipient: recipient)
        let hero = ["src": "https://news.example/hero.jpg", "width": "600", "height": "300"]
        let sources = ["https://news.example/o.gif?u=123", "https://news.example/hero.jpg"]
        XCTAssertEqual(all.verdict(tag: "picture", parts: [["srcset": sources[0], "width": "1", "height": "1"], hero], sources: sources), .tracker)
        XCTAssertEqual(all.verdict(tag: "picture", parts: [["srcset": sources[0], "hidden": ""], hero], sources: sources), .tracker)
        XCTAssertEqual(all.verdict(tag: "picture", parts: [["srcset": sources[0], "style": "display:none"], hero], sources: sources), .tracker)
        XCTAssertEqual(all.verdict(tag: "picture", parts: [hero, ["src": "https://news.example/b.gif", "width": "1", "height": "1"]], sources: sources), .tracker)
        XCTAssertEqual(all.verdict(tag: "picture", parts: [["srcset": sources[0]], hero], sources: sources), .load)
    }

    func testAnImageLoadsWithoutTheMessageOnlyWhenEverySourceIsOnAnImageSite() {
        let sites = ImagePolicy(all: false, sites: ["cdn.example"], recipient: recipient)
        XCTAssertEqual(sites.verdict(tag: "img", parts: [[:]], sources: ["https://img.cdn.example/a.png"]), .load)
        XCTAssertEqual(sites.verdict(tag: "img", parts: [[:]], sources: ["cid:logo", "https://cdn.example/a.png"]), .load)
        XCTAssertEqual(sites.verdict(tag: "img", parts: [[:]], sources: ["https://cdn.example/a.png", "https://other.example/b.png"]), .leave)
        XCTAssertEqual(sites.verdict(tag: "img", parts: [[:]], sources: ["https://other.example/b.png"]), .leave)
        XCTAssertEqual(sites.verdict(tag: "img", parts: [[:]], sources: ["//cdn.example/a.png"]), .leave)
        let none = ImagePolicy(all: false, sites: [], recipient: recipient)
        XCTAssertEqual(none.verdict(tag: "img", parts: [[:]], sources: ["https://cdn.example/a.png"]), .leave)
    }

    func testAnSVGImageIsNeverFetchedButItsTrackersAreCounted() {
        let all = ImagePolicy(all: true, sites: ["shop.example"], recipient: recipient)
        XCTAssertEqual(all.verdict(tag: "image", parts: [[:]], sources: ["https://shop.example/a.png"]), .leave)
        XCTAssertEqual(all.verdict(tag: "image", parts: [["width": "1"]], sources: ["https://shop.example/a.png"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "image", parts: [[:]], sources: ["https://ct.sendgrid.net/o.gif"]), .tracker)
        XCTAssertEqual(all.verdict(tag: "picture", parts: [[:]], sources: ["https://shop.example/a.png"]), .load)
    }

    func testHideImagesShowsOnlyWhenEveryHostOfSomeImageLoads() {
        let sites = ImagePolicy(all: false, sites: ["cdn.example"], recipient: recipient)
        XCTAssertEqual(ImagesPressed.toggled(sites, images: [["img.cdn.example", "other.example"]]), .show)
        XCTAssertEqual(ImagesPressed.toggled(sites, images: [["other.example"], ["img.cdn.example", "cdn.example"]]), .hide)
        XCTAssertEqual(ImagesPressed.toggled(sites, images: [["other.example"]]), .show)
        XCTAssertEqual(ImagesPressed.toggled(sites, images: [[]]), .show)
        XCTAssertEqual(ImagesPressed.toggled(ImagePolicy(all: true, sites: [], recipient: recipient), images: []), .hide)
        XCTAssertFalse(sites.allows(images: [["img.cdn.example", "other.example"]]))
        XCTAssertTrue(sites.allows(images: [["cdn.example"]]))
        XCTAssertEqual(ImagesPressed.hide.allowed(.site("cdn.example")), .neither)
        XCTAssertEqual(ImagesPressed.show.allowed(.site("cdn.example")), .show)
        XCTAssertEqual(ImagesPressed.hide.allowed(.sender("a@b.example")), .show)
    }

    func testAPictureWithASourceItCannotLoadHasNoWebHosts() {
        XCTAssertEqual(ImagePolicy.webHosts(["cid:logo", "https://img.cdn.example/a.png", "http://IMG.cdn.example/b.png"]), ["img.cdn.example"])
        XCTAssertNil(ImagePolicy.webHosts(["https://cdn.example/a.png", "ftp://cdn.example/b.png"]))
        XCTAssertNil(ImagePolicy.webHosts(["https://cdn.example/a.png", "//cdn.example/b.png"]))
        XCTAssertEqual(ImagePolicy.webHosts(["data:image/png;base64,AAAA"]), [])
    }

    func testTheMenuOffersTheSenderItsDomainAndUpToThreeSites() {
        let policy = ImagePolicy(all: false, sites: ["mail.example"], recipient: recipient)
        let offers = ImageOffer.offers(
            lists: TrustLists(imageSites: ["mail.example"]),
            policy: policy,
            sender: "News@Shop.example",
            warnings: [],
            hosts: ["img.shop.example", "mail.example", "cdn.photos.example", "photos.example", "github.io", "fourth.example", "fifth.example"]
        )
        XCTAssertEqual(offers, [
            .sender("news@shop.example"),
            .sender("shop.example"),
            .site("shop.example"),
            .site("photos.example"),
            .site("fourth.example"),
        ])
        XCTAssertEqual(offers.map(\.label), [
            "From news@shop.example",
            "From anyone at shop.example",
            "From the site shop.example",
            "From the site photos.example",
            "From the site fourth.example",
        ])
    }

    func testTheMenuOffersNoSenderForAWarnedMessageAFreeMailDomainOrAnImageSender() {
        let none = ImagePolicy(all: false, sites: [], recipient: recipient)
        XCTAssertEqual(ImageOffer.offers(lists: TrustLists(), policy: none, sender: "a@shop.example", warnings: [.fakeReply], hosts: []), [])
        XCTAssertEqual(ImageOffer.offers(lists: TrustLists(), policy: none, sender: "a@shop.example", warnings: nil, hosts: []), [])
        XCTAssertEqual(ImageOffer.offers(lists: TrustLists(), policy: none, sender: "a@gmail.com", warnings: [], hosts: []), [.sender("a@gmail.com")])
        XCTAssertEqual(ImageOffer.offers(lists: TrustLists(imageSenders: ["shop.example"]), policy: none, sender: "a@shop.example", warnings: [], hosts: []), [])
        XCTAssertEqual(ImageOffer.offers(lists: TrustLists(), policy: none, sender: nil, warnings: [], hosts: ["shop.example"]), [.site("shop.example")])
        let all = ImagePolicy(all: true, sites: [], recipient: recipient)
        XCTAssertEqual(ImageOffer.offers(lists: TrustLists(), policy: all, sender: nil, warnings: [], hosts: ["shop.example"]), [])
    }

    func testTheCountReadsAsTheDesktopWritesIt() {
        XCTAssertNil(trackersText(0))
        XCTAssertEqual(trackersText(1), "1 tracker left out")
        XCTAssertEqual(trackersText(3), "3 trackers left out")
    }
}
