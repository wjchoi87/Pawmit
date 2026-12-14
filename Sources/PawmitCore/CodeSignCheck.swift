import Foundation
import Security

/// 업데이트로 받은 앱이 지금 앱과 같은 개발자(Team ID)가 서명한 것인지 확인.
///
/// zip 은 URLSession 으로 받아 quarantine 표시가 없으므로 Gatekeeper·공증 검사를 거치지 않는다.
/// 그래서 바꿔 끼우기 전에 직접 본다: Apple 이 발급한 인증서 사슬, 번들 id, 서명 인증서의 Team ID(OU),
/// 그리고 서명이 깨지지 않았는지(모든 아키텍처·안쪽 코드까지 엄격 검사).
public enum CodeSignCheck {
    public enum Failure: Error, Equatable {
        /// 비교할 값이 형식에 맞지 않음 (요구 조건 문장에 넣을 수 없다)
        case badInput
        /// Security framework 가 거절 (서명 없음·깨짐·다른 Team ID·다른 번들 id 등)
        case rejected(OSStatus)
    }

    /// 지금 실행 중인 앱의 Team ID. ad-hoc·서명 없음이면 nil
    public static func currentTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return teamID(of: staticCode)
    }

    /// 디스크의 앱 번들 Team ID. ad-hoc·서명 없음이면 nil
    public static func teamID(ofAppAt url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        return teamID(of: code)
    }

    private static func teamID(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, isTeamID(team) else { return nil }
        return team
    }

    /// 코드 서명 요구 조건 문장. 값이 형식에 안 맞으면 nil (따옴표 등이 문장을 바꾸지 못하게)
    public static func requirement(bundleID: String, teamID: String) -> String? {
        guard isTeamID(teamID), isBundleID(bundleID) else { return nil }
        return "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    /// `url` 의 앱이 bundleID·teamID 로 올바르게 서명됐는지. 아니면 throw
    public static func verify(appAt url: URL, bundleID: String, teamID: String) throws {
        guard let text = requirement(bundleID: bundleID, teamID: teamID) else { throw Failure.badInput }
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else { throw Failure.rejected(status) }
        var req: SecRequirement?
        status = SecRequirementCreateWithString(text as CFString, [], &req)
        guard status == errSecSuccess, let req else { throw Failure.rejected(status) }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        status = SecStaticCodeCheckValidity(code, flags, req)
        guard status == errSecSuccess else { throw Failure.rejected(status) }
    }

    /// Apple Team ID: 영문 대문자·숫자 10자
    static func isTeamID(_ s: String) -> Bool {
        s.count == 10 && s.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    /// 번들 id: 영문·숫자·`.`·`-` (1~255자)
    static func isBundleID(_ s: String) -> Bool {
        (1...255).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }
}
