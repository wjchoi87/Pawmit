import AppKit
import Foundation
import PawmitCore

/// 자동 업데이트: 설정의 updateURL을 보고 새 버전이 있으면 zip을 내려받아 현재 Pawmit.app을
/// 교체하고 다시 띄운다. 외부 의존성 없이 URLSession + ditto로 처리한다.
///
/// updateURL 두 가지 방식:
/// 1. GitHub 저장소 주소 (예: `https://github.com/wjchoi87/Pawmit`)
///    → 최신 Release의 태그를 버전으로 비교하고, 첨부된 zip(Pawmit*.zip 우선)을 내려받는다 (`GitHubRelease`).
/// 2. update.json 직접 호스팅:
///    { "version": "0.3.0", "url": "https://…/Pawmit-0.3.0.zip", "notes": "바뀐 점" }
/// zip 안에는 Pawmit.app이 들어 있다. 바꿔 끼우기 전에 지금 앱과 같은 Team ID·번들 id 로 서명됐는지 확인한다 (CodeSignCheck).
@MainActor
final class Updater {
    struct Info: Codable {
        var version: String
        var url: String
        var notes: String?
    }

    enum UpdateError: LocalizedError {
        case noServer, badJSON, badVersion, noAsset, download(String), unsignedBuild, signature
        var errorDescription: String? {
            switch self {
            case .unsignedBuild: return L10n.t("이 빌드는 서명돼 있지 않아 자동 업데이트를 할 수 없어요. 새 버전을 직접 설치해 주세요.")
            case .signature: return L10n.t("내려받은 앱의 서명을 확인할 수 없어 설치하지 않았어요.")
            case .noServer: return L10n.t("업데이트 서버 주소가 설정돼 있지 않아요 (설정 → 일반 → 업데이트).")
            case .badJSON: return L10n.t("업데이트 정보를 읽을 수 없어요 (update.json 또는 GitHub Releases).")
            case .badVersion: return L10n.t("버전 표기를 이해할 수 없어요 (예: 0.3.0).")
            case .noAsset: return L10n.t("최신 Release에 설치 zip이 없어요 (Pawmit-버전.zip을 첨부해 주세요).")
            case .download(let m): return L10n.format("내려받기 실패: %@", m)
            }
        }
    }

    /*
     변경 전 정책: 업데이터는 처음 만들어질 때의 설정을 계속 썼다 (let).
     변경 후 정책: 설정이 바뀌면 Director가 새 설정으로 바꿔 준다 (var).
     변경 이유: 주소 없이 [지금 확인]을 한 번 누른 뒤 주소를 넣고 다시 눌러도 "주소가 없어요"가 떴다 (재시작해야 반영).
     영향 범위: 업데이트 확인·자동 확인이 항상 지금 설정의 updateURL을 쓴다.
     */
    var config: PawmitConfig
    var onStateChange: ((String?) -> Void)?

    /// 진행 상태 문구 (nil = 대기 아님)
    private(set) var status: String? {
        didSet { onStateChange?(status) }
    }

    init(config: PawmitConfig) {
        self.config = config
        Self.cleanupLeftovers()
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// a가 b보다 큰지 (0.1 < 0.2 < 0.2.1 < 1.0)
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            let clean = s.split(separator: "-").first.map(String.init) ?? s
            return clean.split(separator: ".").compactMap { Int($0) }
        }
        let pa = parts(a), pb = parts(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /*
     변경 전 정책: updateURL은 update.json(version·url) 주소만 받았다. GitHub Releases로 배포해도
                  update.json을 따로 올려야 자동 업데이트가 됐다.
     변경 후 정책: updateURL이 GitHub 저장소 주소면 releases/latest API로 최신 태그(v 뗀 값)를 버전으로 비교하고,
                  새 버전이면 Release에 첨부된 zip(Pawmit 이름 우선)과 릴리스 노트를 쓴다. 새 버전인데 zip이 없으면
                  "설치 zip이 없어요" 오류. 같거나 오래된 버전이면 zip 유무와 상관없이 "최신".
                  그 외 주소는 예전처럼 update.json.
     변경 이유: 저장소를 public으로 바꾸고 GitHub Releases(Pawmit-버전.zip 첨부)로 배포하기 때문.
     영향 범위: updateURL에 github.com 주소를 넣은 사용자만 새 경로. update.json 사용자는 그대로.
                private 저장소는 토큰 없이 읽히지 않아 "업데이트 정보를 읽을 수 없어요"가 된다.
     */
    /// 새 버전이면 Info를 돌려준다 (같거나 오래면 nil)
    func check() async throws -> Info? {
        guard let raw = config.updateURL?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { throw UpdateError.noServer }
        if let api = GitHubRelease.latestAPI(for: raw) { return try await checkGitHub(api) }
        guard let url = URL(string: raw) else { throw UpdateError.noServer }
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(from: url) }
        catch { throw UpdateError.badJSON }
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badJSON }
        let info = try JSONDecoder().decode(Info.self, from: data)
        guard Self.isNewer(info.version, than: Self.currentVersion) else { return nil }
        return info
    }

    private func checkGitHub(_ api: URL) async throws -> Info? {
        var req = URLRequest(url: api)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Pawmit/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { throw UpdateError.badJSON }
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let latest = GitHubRelease.parseLatest(data) else {
            throw UpdateError.badJSON
        }
        guard Self.isNewer(latest.version, than: Self.currentVersion) else { return nil }
        guard let zip = latest.zipURL else { throw UpdateError.noAsset }
        return Info(version: latest.version, url: zip, notes: latest.notes)
    }

    /*
     변경 전 정책: 앱을 바꿔 끼운 뒤 NSWorkspace.openApplication 으로 새 앱을 열고 1초 뒤 이 앱을 종료했다.
     변경 후 정책: 분리된 셸(Relaunch)이 이 앱 pid 가 끝나길 기다렸다가 새 앱을 연다. 이 앱은 그 셸을 띄운 뒤 바로 종료한다.
                  셸을 못 띄우면 예전 방식(openApplication + 1초 뒤 종료)으로 돌아간다.
     변경 이유: 업데이트 설치 뒤 자동 재실행이 안 됐다 (소유자 2026-12-14). LaunchServices 는 같은 앱이 떠 있으면 새로 띄우지 않고,
               떠도 옛 앱이 아직 socket 을 잡고 있어 '이미 실행 중'으로 스스로 꺼졌다.
     영향 범위: 업데이트 설치 마지막 재실행 단계만. 내려받기·교체는 그대로.
     */
    /*
     변경 전 정책: 내려받은 zip 안의 Pawmit.app 을 검사 없이 바꿔 끼웠다. URLSession 으로 받아 quarantine 이 없으니
                  Gatekeeper·공증 검사도 거치지 않았다 (HTTPS 와 GitHub 만 믿었다).
     변경 후 정책: 바꿔 끼우기 전에 새 앱이 지금 앱과 같은 Team ID 와 번들 id 로, Apple 인증서 사슬로 올바르게 서명됐는지 본다
                  (CodeSignCheck — 모든 아키텍처·안쪽 코드까지 엄격 검사). 아니면 받은 파일을 지우고 설치하지 않는다.
                  지금 앱에 Team ID 가 없으면(ad-hoc 개발 빌드) 비교 기준이 없으니 내려받기 전에 멈춘다.
     변경 이유: 업데이트 경로가 바뀌거나 배포물이 바꿔치기돼도 다른 사람이 서명한 앱이 설치되지 않게 (소유자 2026-12-14).
     영향 범위: 업데이트 설치. Developer ID 배포본끼리는 그대로 업데이트되고, ad-hoc 빌드는 자동 설치를 하지 않는다.
     */
    /// zip 내려받기 → 해제 → 서명 확인 → 현재 앱 교체 → 새 앱 실행. 성공하면 이 앱은 종료된다.
    func downloadAndInstall(_ info: Info) async throws {
        guard let team = CodeSignCheck.currentTeamID() else {
            Log.info("update \(info.version): 지금 앱에 Team ID 가 없어 자동 설치하지 않음")
            throw UpdateError.unsignedBuild
        }
        status = L10n.format("내려받는 중… %@", info.version)
        guard let zipURL = URL(string: info.url) else { throw UpdateError.badJSON }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pawmit-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let zipPath = tmp.appendingPathComponent("update.zip")
        do {
            let (zipData, _) = try await URLSession.shared.data(from: zipURL)
            try zipData.write(to: zipPath)
        } catch { throw UpdateError.download(error.localizedDescription) }
        status = L10n.t("설치하는 중…")
        // ditto로 zip 해제 (앱 번들 권한·xattr 보존)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", zipPath.path, tmp.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw UpdateError.download(L10n.t("zip 해제 실패")) }
        guard FileManager.default.fileExists(atPath: tmp.appendingPathComponent("Pawmit.app").path) else {
            throw UpdateError.download(L10n.t("zip 안에 Pawmit.app이 없어요"))
        }
        let fm = FileManager.default
        let newApp = tmp.appendingPathComponent("Pawmit.app")
        // 서명 확인: 지금 앱과 같은 Team ID·번들 id 가 아니면 받은 것을 지우고 멈춘다
        do {
            try CodeSignCheck.verify(appAt: newApp, bundleID: Bundle.main.bundleIdentifier ?? "dev.pawmit.Pawmit", teamID: team)
        } catch {
            Log.info("update \(info.version): 서명 확인 실패(\(error)) — 설치하지 않음")
            try? fm.removeItem(at: tmp)
            throw UpdateError.signature
        }
        // 교체: 새 앱을 잠깐 옆으로 옮기고, 실행 중인 앱 이름을 바꾼 뒤 새 앱을 제자리에
        let cur = Bundle.main.bundleURL                          // …/Pawmit.app
        let staging = cur.deletingLastPathComponent().appendingPathComponent("Pawmit.new.app")
        let oldApp = cur.deletingLastPathComponent().appendingPathComponent("Pawmit.old.app")
        try? fm.removeItem(at: staging)
        try fm.moveItem(at: newApp, to: staging)
        try? fm.removeItem(at: oldApp)
        try fm.moveItem(at: cur, to: oldApp)
        try fm.moveItem(at: staging, to: cur)
        status = L10n.t("다시 시작하는 중…")
        // 이 앱이 끝난 뒤 새 앱을 여는 셸을 띄우고 종료 (Relaunch 주석)
        do {
            try Relaunch.spawn(waitingFor: ProcessInfo.processInfo.processIdentifier, cur.path)
            Log.info("update \(info.version): 종료 뒤 다시 실행")
        } catch {
            Log.info("update \(info.version): 재실행 셸 실패(\(error)) → 바로 열기")
            NSWorkspace.shared.openApplication(at: cur, configuration: .init()) { _, _ in }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        NSApp.terminate(nil)
    }

    /// 지난 업데이트가 남긴 Pawmit.old.app 정리
    static func cleanupLeftovers() {
        let fm = FileManager.default
        let dir = Bundle.main.bundleURL.deletingLastPathComponent()
        for name in ["Pawmit.old.app", "Pawmit.new.app"] {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}
