import XCTest
import UIKit
@testable import CineShowcase

final class AvatarTests: XCTestCase {
    func testAllAvatarImagesExist() {
        XCTAssertEqual(Avatar.count, 16)
        for index in 0..<16 {
            XCTAssertNotNil(UIImage(named: Avatar.imageName(for: index)), "Missing avatar at index \(index)")
        }
        XCTAssertEqual(Avatar.imageName(for: -1), "avatar-01")
        XCTAssertEqual(Avatar.imageName(for: 16), "avatar-01")
    }
}
