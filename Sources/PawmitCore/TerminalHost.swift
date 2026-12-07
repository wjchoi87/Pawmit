import Darwin

/// 터미널을 품고 있는 데스크탑 앱(Muxy·BeamLink·Xita) 판별.
///
/// 이 앱들은 Terminal.app·iTerm2처럼 `TERM_PROGRAM`·`__CFBundleIdentifier`를 믿을 만하게 남기지 않는다.
/// (Muxy는 muxy-server, BeamLink는 beamlink-terminal-runtime 프로세스가 셸을 띄운다.) 그래서 env 힌트가 없으면
/// 에이전트 프로세스의 부모 체인에서 가장 가까운 앱 번들 실행 파일을 보고 정한다.
public enum TerminalHost: Equatable {
    /// Muxy 데스크탑. sessionID가 있으면 `muxy session show <id>`로 그 탭을 연다.
    case muxy(sessionID: String?)
    /// BeamLink. 밖에서 특정 탭을 고르는 수단(URL scheme·CLI)이 없어 앱만 앞으로 온다.
    case beamLink
    /// Xita 데스크탑(앱 안 터미널·데몬이 돌리는 채팅/작업). 탭 id를 밖에 주지 않아 앱만 앞으로 온다.
    case xita

    public static let muxyBundle = "com.muxy.app"
    public static let beamLinkBundle = "com.beamlink.mac"

    /// env와 부모 프로세스 실행 파일 경로(가까운 것부터)로 호스트를 고른다.
    /// 가장 가까운 `.app/Contents/` 실행 파일이 다른 앱(iTerm2 등)이면 nil — 기존 터미널 분기가 맡는다.
    public static func detect(env: [String: String], ancestors: [String]) -> TerminalHost? {
        if let sid = env["MUXY_SESSION_ID"], isSessionID(sid) { return .muxy(sessionID: sid) }
        let program = (env["TERM_PROGRAM"] ?? "").lowercased()
        for path in ancestors {
            let p = path.lowercased()
            guard p.contains(".app/contents/") else { continue }
            if p.contains("/muxy.app/") { return .muxy(sessionID: nil) }
            if p.contains("/beamlink.app/") { return .beamLink }
            // Terminal.app 등에서 띄운 xita CLI(Xita.app/Contents/Helpers/xita)는 TERM_PROGRAM이 있다 → 그 터미널로 보낸다
            if p.contains("/xita.app/") { return program.isEmpty || program == "xita" ? .xita : nil }
            return nil
        }
        return nil
    }

    /// CLI 인자로 넘겨도 되는 세션 id (옵션으로 읽히지 않게 `-` 시작 금지)
    static func isSessionID(_ s: String) -> Bool {
        (1...128).contains(s.count) && !s.hasPrefix("-")
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." || $0 == ":") }
    }

    /// pid부터 위로 올라가며 실행 파일 경로를 모은다 (launchd(1)에서 멈춤, 최대 32단계). 죽은 pid면 빈 배열.
    public static func ancestorPaths(from pid: Int32) -> [String] {
        var out: [String] = []
        var current = pid
        var seen = Set<Int32>()
        while current > 1, out.count < 32, seen.insert(current).inserted {
            var buf = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(current, &buf, UInt32(buf.count)) > 0 {
                out.append(String(cString: buf))
            }
            guard let parent = parentPID(of: current) else { break }
            current = parent
        }
        return out
    }

    private static func parentPID(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
