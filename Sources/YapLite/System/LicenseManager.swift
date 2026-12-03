import CryptoKit
import Foundation
import IOKit

enum LocalDeviceID {
    static let current: String = {
        let rawUUID: String
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let prop = IORegistryEntryCreateCFProperty(
                service,
                "IOPlatformUUID" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String, !prop.isEmpty {
                rawUUID = prop
            } else {
                rawUUID = fallbackInstallID()
            }
        } else {
            rawUUID = fallbackInstallID()
        }

        let salted = "org.onlyoffline.oobrief.device.v1:\(rawUUID)"
        let digest = SHA256.hash(data: Data(salted.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }()

    private static func fallbackInstallID() -> String {
        let key = "oobrief.fallbackInstallUUID"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }
}

enum PlanTier: String, Codable, Equatable {
    case starter = "starter"       // No email: 30 min max, 2/week (10/month), no AI Briefs
    case freeAccount = "free"      // Verified email (1 Mac): 60 min max, 50/month, no AI Briefs
    case lifetimePro = "lifetime"  // One-time purchase (1 Mac): unlimited length, unlimited meetings, AI Briefs

    var displayName: String {
        switch self {
        case .starter:
            return "Starter (No Account)"
        case .freeAccount:
            return "Free Account"
        case .lifetimePro:
            return "Lifetime Pro"
        }
    }

    var maxMeetingDurationSeconds: Double? {
        switch self {
        case .starter:
            return 30.0 * 60.0 // 30 minutes
        case .freeAccount:
            return 60.0 * 60.0 // 60 minutes (1 hour)
        case .lifetimePro:
            return nil // Unlimited (10+ hour rolling windows)
        }
    }

    var weeklyMeetingLimit: Int? {
        switch self {
        case .starter:
            return 2
        case .freeAccount, .lifetimePro:
            return nil
        }
    }

    var monthlyMeetingLimit: Int? {
        switch self {
        case .starter:
            return 10
        case .freeAccount:
            return 50
        case .lifetimePro:
            return nil
        }
    }

    var allowsAICLI: Bool {
        self == .lifetimePro
    }
}

struct VerifiedLicenseInfo: Codable, Equatable {
    let serialKey: String
    let subject: String
    let issuedAt: Date
    let tier: PlanTier
}

private struct SignedLicensePayload: Codable {
    let v: Int
    let sub: String
    let iat: Int
    let tier: String
    let dev: String?
}

private struct AuthenticatedQuotaLedger: Codable {
    let timestamps: [TimeInterval]
    let mac: String
}

enum QuotaCheckResult: Equatable {
    case allowed
    case blockedReason(String)
}

enum LicenseValidationError: Error, LocalizedError {
    case emptyKey
    case malformedSerial
    case invalidSignature
    case wrongDevice
    case unsupportedVersion
    case invalidEmail
    case portalError(String)

    var errorDescription: String? {
        switch self {
        case .emptyKey:
            return "Paste your license key or click your activation link."
        case .malformedSerial:
            return "Unrecognized license key format."
        case .invalidSignature:
            return "License key verification failed."
        case .wrongDevice:
            return "This license is bound to a different Mac (1 license = 1 Mac)."
        case .unsupportedVersion:
            return "This license key requires a newer version of OO Brief."
        case .invalidEmail:
            return "Enter a valid email address to receive your free 50/month license key."
        case .portalError(let msg):
            return msg
        }
    }
}

enum LicenseManager {
    /// Ed25519 public key corresponding to `.oobrief-signing-key.secret`.
    static let publicKeyBase64 = "Bn66mLiHCNWfnWBq0J6r0eBamGCmuDclyQrkDkm7/Ck="

    /// Base URL of the OnlyOffline licensing portal (`www.onlyoffline.org` avoids 301 POST->GET redirect).
    static let licensingPortalBaseURL = URL(string: "https://www.onlyoffline.org")!
    static let purchasePortalURL = URL(string: "https://www.onlyoffline.org/oobrief/#pricing")!

    private static let storedKeyDefaultsKey = "yaplite.licenseKey"
    private static let meetingTimestampsDefaultsKey = "yaplite.completedMeetingTimestamps"

    private static var supportDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("OOBrief", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var quotaLedgerFileURL: URL {
        supportDirectoryURL.appendingPathComponent(".quota-ledger.json")
    }

    private static var backupCertificateFileURL: URL {
        supportDirectoryURL.appendingPathComponent(".license-cert")
    }

    // MARK: - Device-Authenticated Meeting Usage Ledger (Weekly & Monthly Quotas)

    private static func computeLedgerMAC(for timestamps: [TimeInterval]) -> String {
        let keyData = Data(("oobrief.quota.v1:" + LocalDeviceID.current).utf8)
        let symKey = SymmetricKey(data: SHA256.hash(data: keyData))
        let payload = timestamps.map { String(format: "%.0f", $0) }.joined(separator: ",")
        let code = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: symKey)
        return Data(code).base64EncodedString()
    }

    private static func loadLedgerFileTimestamps() -> [TimeInterval] {
        guard let data = try? Data(contentsOf: quotaLedgerFileURL),
              let ledger = try? JSONDecoder().decode(AuthenticatedQuotaLedger.self, from: data),
              computeLedgerMAC(for: ledger.timestamps) == ledger.mac
        else {
            return []
        }
        return ledger.timestamps
    }

    private static func saveLedgerTimestamps(_ timestamps: [TimeInterval]) {
        UserDefaults.standard.set(timestamps, forKey: meetingTimestampsDefaultsKey)
        let ledger = AuthenticatedQuotaLedger(
            timestamps: timestamps,
            mac: computeLedgerMAC(for: timestamps)
        )
        if let data = try? JSONEncoder().encode(ledger) {
            try? data.write(to: quotaLedgerFileURL, options: .atomic)
        }
    }

    private static func loadRecentTimestamps(now: Date = Date()) -> [TimeInterval] {
        let defaultsRaw = UserDefaults.standard.array(forKey: meetingTimestampsDefaultsKey) as? [TimeInterval] ?? []
        let fileRaw = loadLedgerFileTimestamps()
        let sixtyDaysAgo = now.timeIntervalSince1970 - (62.0 * 86_400.0)
        // Union rounded to whole seconds so clearing UserDefaults does not erase quota history
        var seen = Set<Int>()
        var merged: [TimeInterval] = []
        for ts in (defaultsRaw + fileRaw) where ts >= sixtyDaysAgo {
            let sec = Int(ts.rounded())
            if seen.insert(sec).inserted {
                merged.append(TimeInterval(sec))
            }
        }
        merged.sort()
        return merged
    }

    static func recordCompletedMeeting(at date: Date = Date()) {
        var stamps = loadRecentTimestamps(now: date)
        stamps.append(TimeInterval(Int(date.timeIntervalSince1970.rounded())))
        saveLedgerTimestamps(stamps)
    }

    static func meetingsUsedThisWeek(now: Date = Date()) -> Int {
        let cal = Calendar.current
        guard let weekInterval = cal.dateInterval(of: .weekOfYear, for: now) else { return 0 }
        let start = weekInterval.start.timeIntervalSince1970
        return loadRecentTimestamps(now: now).filter { $0 >= start }.count
    }

    static func meetingsUsedThisMonth(now: Date = Date()) -> Int {
        let cal = Calendar.current
        guard let monthInterval = cal.dateInterval(of: .month, for: now) else { return 0 }
        let start = monthInterval.start.timeIntervalSince1970
        return loadRecentTimestamps(now: now).filter { $0 >= start }.count
    }

    static func checkCanStartMeeting(for tier: PlanTier, now: Date = Date()) -> QuotaCheckResult {
        if let weekMax = tier.weeklyMeetingLimit {
            let weekUsed = meetingsUsedThisWeek(now: now)
            if weekUsed >= weekMax {
                return .blockedReason(
                    "Starter limit reached (\(weekUsed)/\(weekMax) meetings this week). Register your email in Preferences → License for 50 one-hour meetings/month free, or buy Lifetime Pro."
                )
            }
        }

        if let monthMax = tier.monthlyMeetingLimit {
            let monthUsed = meetingsUsedThisMonth(now: now)
            if monthUsed >= monthMax {
                if tier == .starter {
                    return .blockedReason(
                        "Starter monthly limit reached (\(monthUsed)/\(monthMax) meetings). Register your email in Preferences → License for 50 meetings/month free, or buy Lifetime Pro."
                    )
                } else {
                    return .blockedReason(
                        "Free Account monthly limit reached (\(monthUsed)/\(monthMax) meetings this month). Upgrade to a one-time Lifetime Pro license for unlimited meetings & AI briefs."
                    )
                }
            }
        }

        return .allowed
    }

    // MARK: - Cloudflare Worker Free-Pass Request (`POST /api/oobrief/free-pass`)

    static func requestFreeEmailPass(email: String) async throws -> String {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.contains("@"), clean.contains("."), clean.count >= 5 else {
            throw LicenseValidationError.invalidEmail
        }

        var request = URLRequest(url: licensingPortalBaseURL.appendingPathComponent("api/oobrief/free-pass"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([
            "email": clean,
            "deviceId": LocalDeviceID.current
        ])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw LicenseValidationError.portalError(
                "Could not reach onlyoffline.org. Check your connection or paste your license key directly."
            )
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if status >= 200 && status < 300 {
                return (json["message"] as? String) ?? "Sent your license key to \(clean)!"
            }
            if let errMsg = json["error"] as? String {
                throw LicenseValidationError.portalError(errMsg)
            }
        }

        throw LicenseValidationError.portalError("Unable to send activation link (HTTP \(status)).")
    }

    // MARK: - Device-Bound Activation (`OOBA-...` -> `OOB2-...`) & 100% Offline Verification

    static func isCompleteActivationCode(_ rawInput: String) -> Bool {
        let candidate = extractCandidateKey(from: rawInput).uppercased()
        // Format: `OOBA-XXXXX-XXXXX-XXXXX-XXXXX` (28 chars)
        return candidate.hasPrefix("OOBA-") && candidate.count == 28
    }

    static func isOnlineActivationCode(_ rawInput: String) -> Bool {
        extractCandidateKey(from: rawInput).uppercased().hasPrefix("OOBA-")
    }

    static func loadStoredLicense() -> VerifiedLicenseInfo? {
        if let raw = UserDefaults.standard.string(forKey: storedKeyDefaultsKey),
           !raw.isEmpty,
           let verified = try? verify(input: raw) {
            return verified
        }
        if let backup = try? String(contentsOf: backupCertificateFileURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !backup.isEmpty,
           let verified = try? verify(input: backup) {
            UserDefaults.standard.set(verified.serialKey, forKey: storedKeyDefaultsKey)
            return verified
        }
        return nil
    }

    private static func persistVerifiedCertificate(_ verified: VerifiedLicenseInfo) {
        UserDefaults.standard.set(verified.serialKey, forKey: storedKeyDefaultsKey)
        try? verified.serialKey.write(to: backupCertificateFileURL, atomically: true, encoding: .utf8)
    }

    @discardableResult
    static func activate(input: String) throws -> VerifiedLicenseInfo {
        let verified = try verify(input: input)
        persistVerifiedCertificate(verified)
        return verified
    }

    @discardableResult
    static func activateAsync(input: String) async throws -> VerifiedLicenseInfo {
        let candidate = extractCandidateKey(from: input)
        guard !candidate.isEmpty else {
            throw LicenseValidationError.emptyKey
        }

        if candidate.uppercased().hasPrefix("OOBA-") {
            var request = URLRequest(url: licensingPortalBaseURL.appendingPathComponent("api/oobrief/activate-device"))
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode([
                "key": candidate.uppercased(),
                "deviceId": LocalDeviceID.current
            ])

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                throw LicenseValidationError.portalError(
                    "Internet connection is required once to bind this license key to your Mac."
                )
            }

            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if status >= 200 && status < 300,
                   let cert = json["certificate"] as? String {
                    let verified = try verify(input: cert)
                    persistVerifiedCertificate(verified)
                    return verified
                }
                if let errMsg = json["error"] as? String {
                    throw LicenseValidationError.portalError(errMsg)
                }
            }
            throw LicenseValidationError.portalError("Could not activate license key (HTTP \(status)).")
        }

        let verified = try verify(input: candidate)
        persistVerifiedCertificate(verified)
        return verified
    }

    static func deactivate() {
        UserDefaults.standard.removeObject(forKey: storedKeyDefaultsKey)
        try? FileManager.default.removeItem(at: backupCertificateFileURL)
    }

    static func extractCandidateKey(from rawInput: String) -> String {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "oobrief" || scheme == "yaplite" || scheme == "https" || scheme == "http"),
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let keyParam = comps.queryItems?.first(where: { $0.name == "key" || $0.name == "license" })?.value {
            return keyParam.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    static func verify(input: String) throws -> VerifiedLicenseInfo {
        let candidate = extractCandidateKey(from: input)
        guard !candidate.isEmpty else {
            throw LicenseValidationError.emptyKey
        }

        let body: String
        let expectedVersion: Int?
        if candidate.hasPrefix("OOB2-") {
            body = String(candidate.dropFirst(5))
            expectedVersion = 2
        } else if candidate.hasPrefix("OOB1-") || candidate.hasPrefix("YAP1-") {
            body = String(candidate.dropFirst(5))
            expectedVersion = 1
        } else {
            throw LicenseValidationError.malformedSerial
        }

        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw LicenseValidationError.malformedSerial
        }

        let payloadB64 = String(parts[0])
        let sigB64 = String(parts[1])

        guard let pubRaw = Data(base64Encoded: publicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw),
              let payloadData = Data(base64URLDecoded: payloadB64),
              let sigData = Data(base64URLDecoded: sigB64)
        else {
            throw LicenseValidationError.malformedSerial
        }

        guard publicKey.isValidSignature(sigData, for: Data(payloadB64.utf8)) else {
            throw LicenseValidationError.invalidSignature
        }

        guard let decoded = try? JSONDecoder().decode(SignedLicensePayload.self, from: payloadData) else {
            throw LicenseValidationError.malformedSerial
        }

        if let expectedVersion, decoded.v != expectedVersion {
            throw LicenseValidationError.unsupportedVersion
        }
        guard decoded.v == 1 || decoded.v == 2 else {
            throw LicenseValidationError.unsupportedVersion
        }

        // Enforce 1-device-1-license offline hardware binding on v2 certificates
        if decoded.v == 2 {
            guard let boundDev = decoded.dev?.lowercased(),
                  boundDev == LocalDeviceID.current else {
                throw LicenseValidationError.wrongDevice
            }
        }

        let mappedTier: PlanTier
        switch decoded.tier.lowercased() {
        case "lifetime", "pro":
            mappedTier = .lifetimePro
        case "free", "free_account", "free_50":
            mappedTier = .freeAccount
        default:
            mappedTier = .freeAccount
        }

        return VerifiedLicenseInfo(
            serialKey: candidate,
            subject: decoded.sub,
            issuedAt: Date(timeIntervalSince1970: TimeInterval(decoded.iat)),
            tier: mappedTier
        )
    }
}

private extension Data {
    init?(base64URLDecoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 {
            base64 += String(repeating: "=", count: 4 - rem)
        }
        self.init(base64Encoded: base64)
    }
}
