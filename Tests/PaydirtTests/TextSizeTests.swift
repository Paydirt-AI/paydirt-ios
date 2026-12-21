import SwiftUI
import XCTest
@testable import Paydirt

final class TextSizeTests: XCTestCase {
    func testQuestionFollowsThePhoneSettingOnlyUpToTheLimit() {
        XCTAssertEqual(PaydirtTextSize.question(for: .large), .large)
        XCTAssertEqual(PaydirtTextSize.question(for: .xxxLarge), .xxxLarge)
        XCTAssertEqual(PaydirtTextSize.question(for: .accessibility1), .accessibility1)
        XCTAssertEqual(PaydirtTextSize.question(for: .accessibility5), .accessibility1)
    }

    func testQuestionIsNeverSmallerThanTheStandardSize() {
        XCTAssertEqual(PaydirtTextSize.question(for: .xSmall), .large)
        XCTAssertEqual(PaydirtTextSize.question(for: .medium), .large)
    }
}
