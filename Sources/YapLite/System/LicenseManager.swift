import CryptoKit
import Foundation

struct VerifiedLicenseInfo: Codable, Equatable {
    let serialKey: String
    let subject: String
    let issuedAt: Date
    let tier: String
}

private struct SignedLicensePayload: Codable {
    let v: Int
    let sub: String
    let iat: Int
    let tier: String
}

enum LicenseValidationError: Error, LocalizedError {
    case emptyKey
    case malformedSerial
    case invalidSignature
    case unsupportedVersion

    var errorDescription: String? {
        switch self {
        case .emptyKey:
            return "Paste a license serial (YAP1-…) or click your yaplite://activate link."
        case .malformedSerial:
            return "Unrecognized serial format. Expected a key starting with YAP1-."
        case .invalidSignature:
            return "License signature verification failed."
        case .unsupportedVersion:
            return "This license key requires a newer version of YapLite."
        }
    }
}

enum LicenseManager {
    /// Ed25519 public key corresponding to your offline `.yaplite-signing-key.secret`.
    /// Safe to publish openly in open-source code—only the private key can mint valid signatures.
    static let publicKeyBase64 = "Bn66mLiHCNWfnWBq0J6r0eBamGCmuDclyQrkDkm7/Ck="

    /// Update this URL to your Stripe / Polar.sh / Lemon Squeezy checkout page when ready.
    static let purchasePortalURL = URL(string: "https://github.com/mandar-karhade/YapLite#license")!

    /// Generous built-in free AI CLI & custom-prompt runs before requiring a one-time license.
    /// Local audio capture + MOSS speaker diarization + Transcript Studio remain 100% free forever.
    static let freeAIRunsIncluded = 20

    private static let storedKeyDefaultsKey = "yaplite.licenseKey"
    private static let aiRunsUsedDefaultsKey = "yaplite.aiRunsUsed"

    static var aiRunsUsed: Int {
        max(0, UserDefaults.standard.integer(forKey: aiRunsUsedDefaultsKey))
    }

    static func recordAIRunUsed() {
        let next = aiRunsUsed + 1
        UserDefaults.standard.set(next, forKey: aiRunsUsedDefaultsKey)
    }

    static func loadStoredLicense() -> VerifiedLicenseInfo? {
        guard let raw = UserDefaults.standard.string(forKey: storedKeyDefaultsKey),
              !raw.isEmpty
        else { return nil }
        return try? verify(input: raw)
    }

    @discardableResult
    static func activate(input: String) throws -> VerifiedLicenseInfo {
        let verified = try verify(input: input)
        UserDefaults.standard.set(verified.serialKey, forKey: storedKeyDefaultsKey)
        return verified
    }

    static func deactivate() {
        UserDefaults.standard.removeObject(forKey: storedKeyDefaultsKey)
    }

    /// Extracts the `key` parameter from a `yaplite://activate?key=YAP1-...` URL, or returns the trimmed input.
    static func extractCandidateKey(from rawInput: String) -> String {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "yaplite",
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

        guard candidate.hasPrefix("YAP1-") else {
            throw LicenseValidationError.malformedSerial
        }

        let body = String(candidate.dropFirst(5))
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

        guard decoded.v == 1 else {
            throw LicenseValidationError.unsupportedVersion
        }

        return VerifiedLicenseInfo(
            serialKey: candidate,
            subject: decoded.sub,
            issuedAt: Date(timeIntervalSince1970: TimeInterval(decoded.iat)),
            tier: decoded.tier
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
