import Foundation
import PixelFocusCore
import Security

/// This app's own signature, and checks of other bundles against a code requirement, through the
/// Security framework (no `codesign` subprocess, no command-line quoting).
nonisolated enum CodeSigning {   // pure Security calls: used from any thread
    struct Info {
        var teamID: String?
        var isDeveloperID: Bool
        var isAppleDevelopment = false
    }

    /// How the running app is signed (nil fields when ad-hoc).
    static let current: Info = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var raw: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
              let info = raw as? [String: Any] else { return Info(teamID: nil, isDeveloperID: false) }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        let summary = leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        return Info(teamID: team, isDeveloperID: UpdateTrust.isDeveloperID(certificateSummary: summary),
                    isAppleDevelopment: summary?.hasPrefix("Apple Development:") == true)
    }()

    /// For `pixelfocus doctor`.
    static var reportSigning: DoctorReport.Signing {
        guard let team = current.teamID else { return .adHoc }
        if current.isDeveloperID { return .developerID(team: team) }
        return current.isAppleDevelopment ? .appleDevelopment(team: team) : .adHoc
    }

    /// The requirement updates must meet (nil = only an intact signature is required).
    static var updateRequirement: String? {
        UpdateTrust.requirement(teamID: current.teamID, isDeveloperID: current.isDeveloperID)
    }

    /// Whether the bundle's signature is intact (every architecture and nested code) and, if
    /// given, satisfies `requirement`.
    static func isValid(_ url: URL, requirement: String?) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var req: SecRequirement?
        if let requirement {
            guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess else { return false }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(staticCode, flags, req) == errSecSuccess
    }
}
