import XCTest
@testable import OrivioTV

/// The export codes carry every installed link once, in order, within the page limit.
final class NTVAddonExportTests: XCTestCase {
    private func addon(_ url: String) -> InstalledAddon {
        InstalledAddon(manifestURL: url, manifest: AddonManifest(id: url, name: "Fixture", version: nil,
            description: nil, logo: nil, types: ["movie"], idPrefixes: nil, catalogs: nil, resources: [.simple("stream")]))
    }

    func testLinksSkipTheDefaultAddonAndDuplicates() {
        let links = NTVAddonExport.links(from: [
            addon(AddonManager.cinemetaURL),
            addon("https://one.invalid/manifest.json"),
            addon("https://two.invalid/config/manifest.json"),
            addon("https://one.invalid/manifest.json")
        ])
        XCTAssertEqual(links, ["https://one.invalid/manifest.json", "https://two.invalid/config/manifest.json"])
    }

    func testPagesKeepEveryLinkInOrderWithinTheLimit() {
        let links = (1...30).map { "https://addon\($0).invalid/" + String(repeating: "k", count: 80) + "/manifest.json" }
        let pages = NTVAddonExport.pages(links, limit: 400)
        XCTAssertGreaterThan(pages.count, 1)
        var restored: [String] = []
        for (index, page) in pages.enumerated() {
            let lines = page.text.components(separatedBy: "\n")
            XCTAssertTrue(lines[0].hasPrefix("nTV addons \(index + 1)/\(pages.count)"), "A header line, never a bare link.")
            let body = Array(lines.dropFirst())
            XCTAssertEqual(body.count, page.count)
            XCTAssertLessThanOrEqual(body.reduce(0) { $0 + $1.utf8.count + 1 }, 400)
            restored += body
        }
        XCTAssertEqual(restored, links)
    }

    func testALongLinkGetsAPageOfItsOwn() {
        let long = "https://long.invalid/" + String(repeating: "x", count: 1500) + "/manifest.json"
        let pages = NTVAddonExport.pages(["https://a.invalid/manifest.json", long, "https://b.invalid/manifest.json"])
        XCTAssertEqual(pages.map(\.count), [1, 1, 1])
        XCTAssertTrue(pages[1].text.hasSuffix(long))
    }

    func testLinksTooLongForACodeAreNamedNotDropped() {
        let long = addon("https://long.invalid/" + String(repeating: "x", count: NTVAddonExport.linkLimit) + "/manifest.json")
        XCTAssertTrue(NTVAddonExport.links(from: [long]).isEmpty)
        XCTAssertEqual(NTVAddonExport.tooLong(in: [long, addon("https://short.invalid/manifest.json")]), ["Fixture"])
    }

    func testHeaderIsASCII() {
        let page = NTVAddonExport.pages(["https://a.invalid/manifest.json"])[0]
        XCTAssertTrue(page.text.components(separatedBy: "\n")[0].allSatisfy(\.isASCII))
    }

    func testNoLinksNoPages() {
        XCTAssertTrue(NTVAddonExport.pages([]).isEmpty)
    }
}
