import XCTest
import UIKit
@testable import dressed

@MainActor
final class ProfilePhotoCropTests: XCTestCase {
    func testPortraitCannotPanBeyondCoveredSquare() {
        let offset = ProfilePhotoCrop.clampedOffset(CGSize(width: 10, height: -10),
                                                    imageSize: CGSize(width: 100, height: 200), zoom: 1)
        XCTAssertEqual(offset.width, 0, accuracy: 0.0001)
        XCTAssertEqual(offset.height, -0.5, accuracy: 0.0001)
    }

    func testZoomedLandscapeClampsBothAxes() {
        let offset = ProfilePhotoCrop.clampedOffset(CGSize(width: -10, height: 10),
                                                    imageSize: CGSize(width: 200, height: 100), zoom: 2)
        XCTAssertEqual(offset.width, -1.5, accuracy: 0.0001)
        XCTAssertEqual(offset.height, 0.5, accuracy: 0.0001)
    }

    func testRenderedCropIsBoundedSquareAndReencodesImage() throws {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 200)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
        }
        let bytes = try ProfilePhotoCrop.jpeg(image: source, zoom: 2, offset: CGSize(width: 50, height: -50))
        let decoded = try XCTUnwrap(UIImage(data: bytes))
        XCTAssertEqual(decoded.size, CGSize(width: 512, height: 512))
        XCTAssertLessThanOrEqual(bytes.count, FirebaseStorageProfilePhotoService.maxBytes)
        XCTAssertEqual(decoded.imageOrientation, .up)
    }
}
