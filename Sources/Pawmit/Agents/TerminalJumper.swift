import AppKit
import PawmitCore

/// 알림을 보낸 에이전트의 터미널(탭)로 이동.
///
/// bezel(MIT, boxed-dev/bezel)의 `TerminalJumpPlan`·`TerminalJumper`·`TerminalJumpSecurity`를 줄여 옮겼다.
/// 그 세션으로 이동. Claude 데스크탑·Codex 앱 안 세션이면 그 대화를 바로 연다
/// (claude://code/continue?session=…, codex://threads/<id>). Muxy·BeamLink·Xita 안 터미널이면 그 앱(Muxy·BeamLink는 그 탭)으로.
/// 아니면 tmux → iTerm2 → Terminal.app → kitty → IDE 작업공간 → 앱 활성화 순.
enum TerminalJumper {
    /*
     * 변경 전 정책: 터미널 힌트(TERM_PROGRAM·앱 bundle·tmux)가 없으면 아무것도 열지 않았다.
     * 변경 후 정책: xita 알림인데 터미널 힌트가 없으면 Xita.app을 연다.
     * 변경 이유: xita 데몬이 돌리는 웹·데스크탑 채팅과 작업 터미널은 Xita.app 안에 있어 갈 터미널 앱이 없다.
     * 영향 범위: agent == .xita이고 터미널 힌트가 없는 알림의 "터미널에서" 버튼. 터미널에서 띄운 xita는 기존 순서대로 간다.
     *
     * 2026-12-10: 앱만 여는 대신 그 자리를 연다 — 앱 안 터미널 탭(`XITA_TERMINAL_ID`)이면 `xita://terminal?id=`,
     *   터미널 힌트 없는 웹·데스크탑 채팅이면 `xita://session?id=`(hook 의 session_id). 이 판정은 아래 TerminalHost.detect 보다 먼저 —
     *   데몬이 돌린 턴의 훅은 부모 체인이 Xita.app 이라 detect 가 앱만 열기 때문이다. 터미널 힌트가 있으면(xita 가 데몬 경유 cli 턴에도
     *   그 터미널의 식별 변수를 훅에 넘긴다) detect 가 그 터미널로 보낸다 (AppSessions.xitaURL).
     */
    /*
     * 변경 전 정책: Muxy·BeamLink·Xita 데스크탑 안 터미널을 따로 알아보지 못해 끝의 bundle 추정으로 떨어졌다 (탭 이동 없음, 앱도 못 여는 경우 있음).
     * 변경 후 정책: MUXY_SESSION_ID가 있으면 `muxy session show <id>`로 그 탭을 열고 Muxy를 앞으로 올린다.
     *            env 힌트가 없으면 에이전트(ppid)의 부모 체인에서 가장 가까운 앱이 Muxy·BeamLink·Xita인지 보고 그 앱을 연다.
     * 변경 이유: 이 앱들은 별도 server/runtime 프로세스가 셸을 띄워 TERM_PROGRAM·bundle 힌트가 없거나 믿을 수 없다.
     * 영향 범위: Claude·Codex 데스크탑 앱 분기 다음, 기존 xita·tmux·iTerm2·Terminal.app 분기 앞. 가장 가까운 앱이 다른 터미널이면 기존 순서 그대로.
     *          BeamLink·Xita는 밖에서 특정 탭을 고르는 수단이 없어 앱 활성화까지만 한다.
     *
     * 2026-12-14: BeamLink 도 그 탭으로 — `BEAMLINK_TERMINAL_ID` 가 있으면 `beamlink://terminal/<id>` 를 연다 (TerminalHost.detect 주석).
     */
    static func jump(_ env: HookEnvelope, cwd: String?) {
        let hint = env.env
        let tty = env.tty
        let program = (hint["TERM_PROGRAM"] ?? "").lowercased()
        let bundle = (hint["__CFBundleIdentifier"] ?? "").lowercased()
        let session = AgentAdapters.normalize(env).sessionID

        DispatchQueue.global(qos: .userInitiated).async {
            if bundle == AppSessions.claudeDesktopBundle {
                if let session, let local = AppSessions.claudeLocalSessionID(cliSessionID: session),
                   let url = AppSessions.claudeDesktopURL(localSessionID: local) {
                    Log.info("terminal jump → Claude 앱 대화 \(local)")
                    open(url)
                } else {
                    Log.info("terminal jump → Claude 앱 (대화를 못 찾음)")
                    activate(AppSessions.claudeDesktopBundle)
                }
                return
            }
            if bundle == AppSessions.codexAppBundle {
                if let session, let url = AppSessions.codexThreadURL(sessionID: session) {
                    open(url)
                } else {
                    activate(AppSessions.codexAppBundle)
                }
                return
            }
            // xita: 앱 안 터미널 탭·웹/데스크탑 채팅이면 그 자리로 (AppSessions.xitaURL 주석).
            // 터미널 힌트가 있으면 nil → 아래 detect 가 그 터미널(Muxy 는 그 탭)로 보낸다
            if AgentKind(loose: env.agent) == .xita, let url = AppSessions.xitaURL(env: hint, sessionID: session) {
                Log.info("terminal jump → Xita 앱 \(url.host ?? "")")
                open(url)
                return
            }
            if let host = TerminalHost.detect(env: hint, ancestors: TerminalHost.ancestorPaths(from: env.ppid)) {
                jump(to: host)
                return
            }
            if AgentKind(loose: env.agent) == .xita, program.isEmpty, bundle.isEmpty, hint["TMUX_PANE"] == nil {
                Log.info("terminal jump → Xita 앱 (터미널 힌트 없음)")
                activate(AppSessions.xitaAppBundle)
                return
            }
            if let pane = hint["TMUX_PANE"], isSafe(pane) {
                var args = ["select-pane", "-t", pane]
                if let tmux = hint["TMUX"], let socket = tmux.split(separator: ",").first.map(String.init), isSafe(socket), !socket.isEmpty {
                    args = ["-S", socket] + args
                }
                for path in ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"] where FileManager.default.fileExists(atPath: path) {
                    _ = run(path, args)
                    break
                }
            }
            if program.contains("iterm") || bundle.contains("iterm") || hint["ITERM_SESSION_ID"] != nil {
                let guid = hint["ITERM_SESSION_ID"].map { s -> String in s.split(separator: ":").last.map(String.init) ?? s }
                if selectITerm(guid: guid, tty: tty) { return }
                activate("com.googlecode.iterm2")
                return
            }
            if program.contains("apple_terminal") || bundle == "com.apple.terminal" {
                if let tty, selectTerminalApp(tty: tty) { return }
                activate("com.apple.Terminal")
                return
            }
            if let kitty = hint["KITTY_WINDOW_ID"], isSafe(kitty) {
                _ = run("/usr/bin/env", ["kitty", "@", "focus-window", "--match", "id:\(kitty)"])
                activate("net.kovidgoyal.kitty")
                return
            }
            if program.contains("vscode") || bundle.contains("visualstudiocode") || bundle.contains("todesktop") || hint["CURSOR_TRACE_ID"] != nil {
                let cli = bundle.contains("todesktop") || hint["CURSOR_TRACE_ID"] != nil ? "cursor" : "code"
                if let cwd, isSafe(cwd), run("/usr/bin/env", [cli, "-r", cwd]) { return }
            }
            if let guess = bundleGuess(program: program, bundle: hint["__CFBundleIdentifier"]) {
                activate(guess)
            }
        }
    }

    private static func jump(to host: TerminalHost) {
        switch host {
        case .muxy(let sid):
            if let sid, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: TerminalHost.muxyBundle) {
                // show는 탭만 열고 앱을 앞으로 올리지 않으니 이어서 activate
                let ok = run(app.appendingPathComponent("Contents/MacOS/muxy").path, ["session", "show", sid])
                Log.info("terminal jump → Muxy 세션 \(sid) (show \(ok ? "ok" : "실패"))")
            } else {
                Log.info("terminal jump → Muxy 앱")
            }
            activate(TerminalHost.muxyBundle)
        case .beamLink(let tid):
            // 딥링크는 BeamLink 를 앞으로 가져오며 그 탭·페인으로 간다. id 가 없거나 못 쓰면 앱만
            if let tid, let url = TerminalHost.beamLinkURL(terminalID: tid) {
                Log.info("terminal jump → BeamLink 탭 \(tid)")
                open(url)
            } else {
                Log.info("terminal jump → BeamLink 앱")
                activate(TerminalHost.beamLinkBundle)
            }
        case .xita:
            Log.info("terminal jump → Xita 앱")
            activate(AppSessions.xitaAppBundle)
        }
    }

    private static func selectITerm(guid: String?, tty: String?) -> Bool {
        guard guid != nil || tty != nil else { return false }
        var match = "set matched to false\n"
        if let guid {
            match += "try\nif unique ID of s is \"\(escape(guid))\" then set matched to true\nend try\n"
        }
        if let tty {
            match += "if not matched then\ntry\nif tty of s is \"\(escape(tty))\" then set matched to true\nend try\nend if\n"
        }
        let script = """
        tell application "iTerm2"
          if not (it is running) then error "not running"
          activate
          repeat with w in windows
            repeat with t in tabs of w
              repeat with s in sessions of t
                \(match)
                if matched then
                  select w
                  select t
                  select s
                  set index of w to 1
                  return "ok"
                end if
              end repeat
            end repeat
          end repeat
          error "no match"
        end tell
        """
        return appleScript(script)
    }

    private static func selectTerminalApp(tty: String) -> Bool {
        let full = escape(tty)
        let short = escape(tty.replacingOccurrences(of: "/dev/", with: ""))
        let script = """
        tell application "Terminal"
          activate
          repeat with w in windows
            repeat with t in tabs of w
              set tabTTY to tty of t as text
              if tabTTY is "\(full)" or tabTTY contains "\(short)" then
                set frontmost of w to true
                set selected of t to true
                return "ok"
              end if
            end repeat
          end repeat
          error "no match"
        end tell
        """
        return appleScript(script)
    }

    private static func appleScript(_ source: String) -> Bool {
        var ok = false
        DispatchQueue.main.sync {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            ok = error == nil
            if let error { Log.info("terminal jump AppleScript 실패: \(error[NSAppleScript.errorNumber] ?? "?")") }
        }
        return ok
    }

    /// 앱 주소(claude://, codex://) 열기 — 주소를 받은 앱이 앞으로 오면서 그 대화로 간다
    private static func open(_ url: URL) {
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    }

    private static func activate(_ bundleID: String) {
        DispatchQueue.main.async {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                app.activate()
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    private static func bundleGuess(program: String, bundle: String?) -> String? {
        if program.contains("ghostty") { return "com.mitchellh.ghostty" }
        if program.contains("warp") { return "dev.warp.Warp-Stable" }
        if program.contains("wezterm") { return "com.github.wez.wezterm" }
        if program.contains("kitty") { return "net.kovidgoyal.kitty" }
        if program.contains("zed") { return "dev.zed.Zed" }
        return bundle
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// AppleScript 문자열 리터럴 안에 넣을 값 이스케이프 (bezel TerminalJumpSecurity)
    static func escape(_ value: String) -> String {
        var out = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00..<0x20, 0x7F...0x9F: continue
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func isSafe(_ s: String) -> Bool {
        !s.isEmpty && !s.contains("\0") && !s.contains("\n") && !s.contains("\r")
    }
}
