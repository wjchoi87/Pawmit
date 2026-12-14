import XCTest
@testable import PawmitCore

/// 업데이트 뒤 재실행: 앱(pid)이 끝난 다음에야 새 앱을 연다
final class RelaunchTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// 기다리는 프로세스가 살아 있는 동안은 열지 않고, 끝나면 연다
    func testWaitsForPidThenRuns() throws {
        let dir = try tempDir()
        // 공백·$·따옴표가 든 경로도 셸이 해석하지 않고 그대로 넘긴다
        let marker = dir.appendingPathComponent("Paw mit $(x) 'q'.app").path
        let app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["1"]
        try app.run()

        let helper = try Relaunch.spawn(waitingFor: app.processIdentifier, then: "/usr/bin/touch", marker)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "앱이 아직 돌 때 열면 안 된다")

        app.waitUntilExit()
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "앱이 끝나면 연다")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("x").path))
    }

    /// 이미 끝난 pid 면 바로 연다
    func testDeadPidRunsAtOnce() throws {
        let marker = try tempDir().appendingPathComponent("done").path
        let start = Date()
        let helper = try Relaunch.spawn(waitingFor: 999_999, then: "/usr/bin/touch", marker)
        helper.waitUntilExit()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker))
    }

    func testArgumentsPassValuesPositionally() {
        let args = Relaunch.shellArguments(waitingFor: 42, "/Applications/Pawmit.app")
        XCTAssertEqual(args.first, "-c")
        XCTAssertEqual(Array(args.suffix(3)), ["42", "/usr/bin/open", "/Applications/Pawmit.app"])
        XCTAssertFalse(args[1].contains("Pawmit.app"), "경로는 스크립트 본문에 넣지 않는다")
    }
}
