import XCTest
@testable import PawmitCore

/// 업데이트로 받은 앱의 서명 확인 (Team ID·번들 id·서명 무결성)
final class CodeSignCheckTests: XCTestCase {
    let team = "4N5S7KDZ56"
    let bundleID = "dev.pawmit.Pawmit"

    func testRequirementText() {
        XCTAssertEqual(CodeSignCheck.requirement(bundleID: bundleID, teamID: team),
                       "anchor apple generic and identifier \"dev.pawmit.Pawmit\" and certificate leaf[subject.OU] = \"4N5S7KDZ56\"")
    }

    /// 따옴표 등으로 요구 조건 문장을 바꾸는 값은 받지 않는다
    func testRequirementRejectsOddValues() {
        XCTAssertNil(CodeSignCheck.requirement(bundleID: bundleID, teamID: "4N5S7KDZ5"))
        XCTAssertNil(CodeSignCheck.requirement(bundleID: bundleID, teamID: "4n5s7kdz56"))
        XCTAssertNil(CodeSignCheck.requirement(bundleID: bundleID, teamID: "\" or true \""))
        XCTAssertNil(CodeSignCheck.requirement(bundleID: "dev.pawmit\" or anchor apple or \"x", teamID: team))
        XCTAssertNil(CodeSignCheck.requirement(bundleID: "", teamID: team))
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: URL(fileURLWithPath: "/nonexistent.app"), bundleID: bundleID, teamID: "x")) {
            XCTAssertEqual($0 as? CodeSignCheck.Failure, .badInput)
        }
    }

    /// Apple 시스템 앱은 Apple 인증서여도 우리 Team·번들이 아니라 거절
    func testRejectsOtherDevelopersApp() throws {
        let calc = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: calc.path))
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: calc, bundleID: bundleID, teamID: team))
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: calc, bundleID: "com.apple.calculator", teamID: team))
    }

    func testMissingAppRejected() {
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: URL(fileURLWithPath: "/nonexistent/Pawmit.app"), bundleID: bundleID, teamID: team))
    }

    // MARK: 실제 배포 빌드 (scripts/build-app.sh 로 Developer ID 서명한 build/Pawmit.app 이 있을 때만)

    private func releaseBuild() throws -> URL {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = root.appendingPathComponent("build/Pawmit.app")
        try XCTSkipUnless(CodeSignCheck.teamID(ofAppAt: app) == team, "Developer ID 로 서명한 build/Pawmit.app 이 없음")
        return app
    }

    /// 테스트용 사본 (원본 빌드는 건드리지 않는다)
    private func copyOf(_ app: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codesign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("Pawmit.app")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = [app.path, copy.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return copy
    }

    func testAcceptsReleaseBuild() throws {
        let app = try copyOf(try releaseBuild())
        XCTAssertNoThrow(try CodeSignCheck.verify(appAt: app, bundleID: bundleID, teamID: team))
    }

    func testRejectsOtherTeamOrBundle() throws {
        let app = try copyOf(try releaseBuild())
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: app, bundleID: bundleID, teamID: "ABCDE12345"))
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: app, bundleID: "dev.pawmit.Other", teamID: team))
    }

    /// 서명 뒤에 바뀐 파일이 있으면 거절
    func testRejectsTamperedBuild() throws {
        let app = try copyOf(try releaseBuild())
        let strings = app.appendingPathComponent("Contents/Resources/en.lproj/Localizable.strings")
        let handle = try FileHandle(forWritingTo: strings)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n\"x\" = \"y\";\n".utf8))
        try handle.close()
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: app, bundleID: bundleID, teamID: team))
    }

    /// 누가 ad-hoc 으로 다시 서명한 앱 (서명은 멀쩡하지만 Apple 인증서·Team 이 없음)
    func testRejectsAdHocResigned() throws {
        let app = try copyOf(try releaseBuild())
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["--force", "--deep", "--sign", "-", "--timestamp=none", app.path]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertNil(CodeSignCheck.teamID(ofAppAt: app))
        XCTAssertThrowsError(try CodeSignCheck.verify(appAt: app, bundleID: bundleID, teamID: team))
    }
}
