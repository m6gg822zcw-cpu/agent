import XCTest
import UIKit
@testable import Wujie

final class IllustrationTests: XCTestCase {
    func testBothHomepageThemesDecodeFromApplicationBundle() throws {
        for image in [HomeIllustration.wisteria,HomeIllustration.waterside] {
            let illustration = try XCTUnwrap(image)
            XCTAssertGreaterThan(illustration.size.width, 900)
            XCTAssertNotNil(illustration.cgImage)
        }
    }
}
