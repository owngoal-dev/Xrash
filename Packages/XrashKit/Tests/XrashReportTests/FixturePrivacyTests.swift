import Foundation
import XCTest

/// Ensures checked-in crash report fixtures never carry real device identifiers
/// (crashReporterKey, vendor identifier, boot session, incident id, or preboot hash).
final class FixturePrivacyTests: XCTestCase {
    private static let zeroUUID = "00000000-0000-0000-0000-000000000000"

    func testReportFixturesAreScrubbedOfDeviceIdentifiers() throws {
        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let files = try FileManager.default.contentsOfDirectory(
            at: fixtures,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        XCTAssertFalse(files.isEmpty)

        let zeroHexRegex = try NSRegularExpression(pattern: #"^0+$"#)
        let syntheticIncidentRegex = try NSRegularExpression(pattern: #"^(00000000|AAAAAAAA)-0000-0000-0000-[0-9A-F]{12}$"#, options: .caseInsensitive)
        let prebootRegex = try NSRegularExpression(pattern: #"/private/preboot/([0-9a-fA-F]{24,})/"#)
        let jsonFieldRegex = try NSRegularExpression(
            pattern: #""(crashReporterKey|deviceIdentifierForVendor|bootSessionUUID|incident|incident_id)"\s*:\s*"([^"]+)""#
        )

        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let fullRange = NSRange(text.startIndex..., in: text)

            for match in jsonFieldRegex.matches(in: text, range: fullRange) {
                let key = (text as NSString).substring(with: match.range(at: 1))
                let value = (text as NSString).substring(with: match.range(at: 2))
                let valueRange = NSRange(value.startIndex..., in: value)
                switch key {
                case "crashReporterKey":
                    XCTAssertNotNil(
                        zeroHexRegex.firstMatch(in: value, range: valueRange),
                        "\(file.lastPathComponent) has non-scrubbed crashReporterKey: \(value)"
                    )
                case "deviceIdentifierForVendor", "bootSessionUUID":
                    XCTAssertEqual(
                        value,
                        Self.zeroUUID,
                        "\(file.lastPathComponent) has non-scrubbed \(key): \(value)"
                    )
                case "incident", "incident_id":
                    XCTAssertNotNil(
                        syntheticIncidentRegex.firstMatch(in: value, range: valueRange),
                        "\(file.lastPathComponent) has non-scrubbed \(key): \(value)"
                    )
                default:
                    break
                }
            }

            for match in prebootRegex.matches(in: text, range: fullRange) {
                let hash = (text as NSString).substring(with: match.range(at: 1))
                let hashRange = NSRange(hash.startIndex..., in: hash)
                XCTAssertNotNil(
                    zeroHexRegex.firstMatch(in: hash, range: hashRange),
                    "\(file.lastPathComponent) has non-scrubbed preboot hash: \(hash)"
                )
            }
        }
    }
}
