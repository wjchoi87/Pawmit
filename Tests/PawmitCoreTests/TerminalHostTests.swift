import XCTest
@testable import PawmitCore

/// 알림 "터미널 열기": Muxy·BeamLink·Xita 데스크탑 안 터미널 판별
final class TerminalHostTests: XCTestCase {
    let zsh = "/bin/zsh"
    let claude = "/Users/test/.local/share/claude/versions/2.1.0"

    func testMuxySessionEnvWins() {
        XCTAssertEqual(TerminalHost.detect(env: ["MUXY_SESSION_ID": "s_ab12-cd"], ancestors: []),
                       .muxy(sessionID: "s_ab12-cd"))
    }

    func testUnsafeMuxySessionIgnored() {
        XCTAssertNil(TerminalHost.detect(env: ["MUXY_SESSION_ID": "--yes"], ancestors: []))
        XCTAssertNil(TerminalHost.detect(env: ["MUXY_SESSION_ID": "a b"], ancestors: []))
    }

    func testMuxyServerAncestor() {
        let chain = [claude, zsh, "/Applications/Muxy.app/Contents/MacOS/muxy-server"]
        XCTAssertEqual(TerminalHost.detect(env: [:], ancestors: chain), .muxy(sessionID: nil))
    }

    func testBeamLinkRuntimeAncestor() {
        let chain = [claude, zsh, "/Applications/BeamLink.app/Contents/Resources/bin/beamlink-terminal-runtime"]
        XCTAssertEqual(TerminalHost.detect(env: ["TERM_PROGRAM": "BeamLink"], ancestors: chain), .beamLink(terminalID: nil))
        XCTAssertEqual(TerminalHost.detect(env: [:], ancestors: chain), .beamLink(terminalID: nil))
    }

    /// BeamLink pane env 의 탭 id 가 있으면 그 탭으로 (beamlink://terminal/<id>)
    func testBeamLinkTerminalIDWins() {
        let chain = [claude, zsh, "/Applications/BeamLink.app/Contents/Resources/bin/beamlink-terminal-runtime"]
        let env = ["TERM_PROGRAM": "BeamLink", "BEAMLINK_TERMINAL_ID": "w3"]
        XCTAssertEqual(TerminalHost.detect(env: env, ancestors: chain), .beamLink(terminalID: "w3"))
        XCTAssertEqual(TerminalHost.beamLinkURL(terminalID: "w3")?.absoluteString, "beamlink://terminal/w3")
    }

    /// BeamLink 에서 띄운 xita 의 턴은 데몬(Xita.app)에서 돈다 — 부모 체인이 Xita.app 이어도 env 로 BeamLink 그 탭으로
    func testXitaDaemonTurnFromBeamLinkGoesToBeamLinkTab() {
        let worker = ["/Users/x/.pawmit/bin/pawmit", "/Applications/Xita.app/Contents/Helpers/xita"]
        XCTAssertEqual(TerminalHost.detect(env: ["TERM_PROGRAM": "BeamLink", "BEAMLINK_TERMINAL_ID": "w12"], ancestors: worker),
                       .beamLink(terminalID: "w12"))
        // 탭 id 를 못 받은 옛 xita 여도 BeamLink 앱은 연다 (전에는 nil → 아무것도 안 열림)
        XCTAssertEqual(TerminalHost.detect(env: ["TERM_PROGRAM": "BeamLink"], ancestors: worker), .beamLink(terminalID: nil))
    }

    /// 딥링크 규칙([A-Za-z0-9_-] 1~128자)에 안 맞는 id 는 주소에 넣지 않는다
    func testUnsafeBeamLinkTerminalIDIgnored() {
        XCTAssertNil(TerminalHost.detect(env: ["BEAMLINK_TERMINAL_ID": "w3;rm"], ancestors: []))
        XCTAssertEqual(TerminalHost.detect(env: ["BEAMLINK_TERMINAL_ID": "../w3", "TERM_PROGRAM": "BeamLink"], ancestors: []),
                       .beamLink(terminalID: nil))
        XCTAssertNil(TerminalHost.beamLinkURL(terminalID: "w3 x"))
        XCTAssertNil(TerminalHost.beamLinkURL(terminalID: ""))
        XCTAssertNil(TerminalHost.beamLinkURL(terminalID: String(repeating: "a", count: 129)))
        XCTAssertNotNil(TerminalHost.beamLinkURL(terminalID: String(repeating: "a", count: 128)))
    }

    func testMuxySessionStillFirst() {
        XCTAssertEqual(TerminalHost.detect(env: ["MUXY_SESSION_ID": "s1", "BEAMLINK_TERMINAL_ID": "w3"], ancestors: []),
                       .muxy(sessionID: "s1"))
    }

    func testXitaDesktopAncestor() {
        let terminal = [claude, zsh, "/Applications/Xita.app/Contents/MacOS/Xita"]
        XCTAssertEqual(TerminalHost.detect(env: [:], ancestors: terminal), .xita)
        let daemon = [claude, "/Applications/Xita.app/Contents/Helpers/xita"]
        XCTAssertEqual(TerminalHost.detect(env: [:], ancestors: daemon), .xita)
        XCTAssertEqual(TerminalHost.detect(env: ["TERM_PROGRAM": "xita"], ancestors: terminal), .xita)
    }

    /// Terminal.app에서 띄운 xita CLI는 Xita 앱이 아니라 기존 Terminal.app 분기로
    func testXitaCLIInsideTerminalAppFallsThrough() {
        let chain = ["/Applications/Xita.app/Contents/Helpers/xita", zsh, "/usr/bin/login",
                     "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"]
        XCTAssertNil(TerminalHost.detect(env: ["TERM_PROGRAM": "Apple_Terminal"], ancestors: chain))
    }

    /// 가장 가까운 앱이 다른 터미널(iTerm2)이면 그 위에 Xita가 있어도 고르지 않는다
    func testNearestOtherAppStops() {
        let chain = [claude, zsh, "/Applications/iTerm.app/Contents/MacOS/iTerm2", "/Applications/Xita.app/Contents/MacOS/Xita"]
        XCTAssertNil(TerminalHost.detect(env: [:], ancestors: chain))
        XCTAssertNil(TerminalHost.detect(env: [:], ancestors: [claude, zsh]))
    }

    func testAncestorPathsOfThisProcess() {
        let paths = TerminalHost.ancestorPaths(from: getpid())
        XCTAssertFalse(paths.isEmpty)
        XCTAssertTrue(TerminalHost.ancestorPaths(from: -1).isEmpty)
    }
}
