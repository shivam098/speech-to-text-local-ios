import Foundation
import XCTest
@testable import ThumbFreeCore

final class PackageTests: XCTestCase {
    // Vendored from thumbfree-mac: only the text vectors are copied here (this repo never stores audio).
    func testTheSharedTestDataIsFound() throws {
        for name in ["formatter.tsv", "layout.tsv"] {
            let text = try String(contentsOf: TestData.vectors(name), encoding: .utf8)
            XCTAssertGreaterThan(text.split(separator: "\n").count, 10, name)
        }
    }
}
