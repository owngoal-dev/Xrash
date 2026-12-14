import Foundation
import XCTest
import XrashProtocol

final class NoticePolicyTests: XCTestCase {
    func testPolicyValidationRejectsExcessiveHiddenProcessNames() {
        let valid = NoticePolicy(
            isEnabled: true,
            kinds: ["crash"],
            hiddenProcessNames: Set((0 ..< NoticePolicy.maximumHiddenProcessNameCount).map { "Proc\($0)" }),
            unreadCount: 0
        )
        XCTAssertTrue(valid.isValid)

        var oversized = valid
        oversized.hiddenProcessNames.insert("OneTooMany")
        XCTAssertFalse(oversized.isValid)
    }

    func testLegacyPolicyWithoutCategoriesDecodesCleanly() throws {
        struct LegacyNoticePolicy: Encodable {
            var isEnabled = true
            var kinds: Set<String> = ["crash", "hang"]
            var hiddenProcessNames: Set<String> = ["Noise"]
            var unreadCount = 3
        }

        let data = try XrashWire.encode(LegacyNoticePolicy())
        let decoded = try XrashWire.decode(NoticePolicy.self, from: data)
        XCTAssertTrue(decoded.isEnabled)
        XCTAssertEqual(decoded.kinds, ["crash", "hang"])
        XCTAssertNil(decoded.categories)
        XCTAssertEqual(decoded.hiddenProcessNames, ["Noise"])
        XCTAssertEqual(decoded.unreadCount, 3)
        XCTAssertTrue(decoded.isValid)
    }
}
