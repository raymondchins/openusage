import XCTest
@testable import OpenUsage

final class SharedCredentialsFileTests: XCTestCase {
    func testParsesPlainExportedAndQuotedValues() {
        let parsed = SharedCredentialsFile.parse("""
        # comment
        DEEPSEEK_API_KEY=sk-plain
        export KENARI_API_KEY="sk-double"
        AI_GATEWAY_API_KEY='sk-$single'
        BAD LINE
        EMPTY=
        """)
        XCTAssertEqual(parsed["DEEPSEEK_API_KEY"], "sk-plain")
        XCTAssertEqual(parsed["KENARI_API_KEY"], "sk-double")
        XCTAssertEqual(parsed["AI_GATEWAY_API_KEY"], "sk-$single")
        XCTAssertNil(parsed["BAD LINE"])
        XCTAssertEqual(parsed["EMPTY"], "")
    }

    func testReaderFallsBackToFileAfterProcessEnvironment() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "ONLY_IN_FILE=from-file\nBOTH=from-file\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ProcessEnvironmentReader(
            processEnvironment: ["BOTH": "from-process"],
            credentialsFile: SharedCredentialsFile(path: url.path),
            launchSnapshot: { nil }
        )
        XCTAssertEqual(reader.value(for: "BOTH"), "from-process")
        XCTAssertEqual(reader.value(for: "ONLY_IN_FILE"), "from-file")
        XCTAssertNil(reader.value(for: "MISSING_EVERYWHERE_KEY"))
    }
}
