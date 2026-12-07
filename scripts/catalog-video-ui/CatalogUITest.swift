import XCTest
final class CatalogUITest: XCTestCase {
    func testShowsEveryPublishedVideo() throws {
        let app = XCUIApplication()
        app.launchEnvironment["CUE_SILENT"] = "1"
        app.launch()
        let tab = app.buttons.matching(NSPredicate(format:"label == 'Videos'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 12), app.debugDescription)
        tab.tap()
        struct Catalog: Decodable { struct Item: Decodable { let id, kind: String }; let items: [Item] }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource:"Pub", withExtension:"json"))
        let expected = Set(try JSONDecoder().decode(Catalog.self, from: Data(contentsOf:url)).items.filter { $0.kind == "video" }.map { "video.item.catalog:" + $0.id })
        XCTAssertFalse(expected.isEmpty)
        var seen = Set<String>()
        for _ in 0..<15 {
            seen.formUnion(app.buttons.allElementsBoundByIndex.map(\.identifier).filter { expected.contains($0) })
            if seen == expected { break }
            app.swipeUp()
        }
        XCTAssertEqual(seen, expected, app.debugDescription)
        print("Verified \(seen.count) individual video buttons")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Published videos"; shot.lifetime = .keepAlways; add(shot)
    }
}
