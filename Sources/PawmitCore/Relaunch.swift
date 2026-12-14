import Foundation

/// 업데이트 뒤 다시 실행: 지금 앱(pid)이 완전히 끝난 다음 새 앱을 연다.
///
/// 앱이 스스로 새 앱을 바로 열면 두 가지로 실패한다 — LaunchServices 는 같은 앱이 떠 있으면 새로 띄우지 않고
/// 떠 있는 것을 앞으로 가져오며, 새 인스턴스가 떠도 옛 앱이 아직 socket 을 잡고 있어 '이미 실행 중'으로 끝난다.
/// 그래서 분리된 `/bin/sh` 가 pid 를 기다렸다가 연다. 앱이 끝나도 이 셸은 launchd 아래에서 계속 돈다.
public enum Relaunch {
    /// 기다리는 최대 시간(초). 지나면 그냥 연다 — 옛 앱이 남아 있으면 새 앱이 '이미 실행 중'으로 알린다.
    public static let maxWaitSeconds = 15

    /// `/bin/sh` 에 넘길 인자. 값은 위치 인자($1·$2·$3)로 넘겨 셸 해석을 거치지 않는다.
    /// - opener: 기다린 뒤 실행할 프로그램 (기본 `/usr/bin/open`, 테스트는 다른 것)
    public static func shellArguments(waitingFor pid: Int32, then opener: String = "/usr/bin/open", _ target: String) -> [String] {
        let polls = maxWaitSeconds * 5
        let script = "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt \(polls) ]; do sleep 0.2; i=$((i+1)); done; exec \"$2\" \"$3\""
        return ["-c", script, "pawmit-relaunch", String(pid), opener, target]
    }

    /// 분리된 셸을 띄운다. 실패하면 throw (호출부는 앱을 끄지 않는다).
    @discardableResult
    public static func spawn(waitingFor pid: Int32, then opener: String = "/usr/bin/open", _ target: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = shellArguments(waitingFor: pid, then: opener, target)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }
}
