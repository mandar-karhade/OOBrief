#!/usr/bin/env swift
import CryptoKit
import Foundation

struct SignedLicensePayload: Codable {
    let v: Int
    let sub: String
    let iat: Int
    let tier: String
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLString: String) {
        var base64 = base64URLString
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        self.init(base64Encoded: base64)
    }
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let primaryKeyFile = cwd.appendingPathComponent(".oobrief-signing-key.secret")
let legacyKeyFile = cwd.appendingPathComponent(".yaplite-signing-key.secret")
let keyFile = FileManager.default.fileExists(atPath: primaryKeyFile.path) || !FileManager.default.fileExists(atPath: legacyKeyFile.path)
    ? primaryKeyFile
    : legacyKeyFile

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "help"

switch cmd {
case "init":
    let privateKey: Curve25519.Signing.PrivateKey
    if FileManager.default.fileExists(atPath: keyFile.path),
       let existingB64 = try? String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
       let raw = Data(base64Encoded: existingB64),
       let loaded = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
        privateKey = loaded
        print("Loaded existing private key at \(keyFile.path)")
    } else {
        privateKey = Curve25519.Signing.PrivateKey()
        let privB64 = privateKey.rawRepresentation.base64EncodedString()
        try (privB64 + "\n").write(to: keyFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
        print("Created new Ed25519 private key at \(keyFile.path) (gitignored)")
    }
    let pubB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    print("PUBLIC_KEY_BASE64=\(pubB64)")

case "issue":
    let subject = args.count > 1 ? args[1] : "Licensed User"
    let tierArg = (args.count > 2 ? args[2] : "lifetime").lowercased()
    let tier = (tierArg == "free") ? "free" : "lifetime"
    let privB64: String
    if let envKey = ProcessInfo.processInfo.environment["OOBRIEF_SIGNING_PRIVATE_KEY"] ?? ProcessInfo.processInfo.environment["YAPLITE_SIGNING_PRIVATE_KEY"], !envKey.isEmpty {
        privB64 = envKey.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if let fileKey = try? String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) {
        privB64 = fileKey
    } else {
        fputs("Missing signing key. Run `swift scripts/license_tool.swift init` first.\n", stderr)
        exit(1)
    }

    guard let rawPriv = Data(base64Encoded: privB64),
          let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawPriv)
    else {
        fputs("Invalid Ed25519 private key.\n", stderr)
        exit(1)
    }

    let payload = SignedLicensePayload(
        v: 1,
        sub: subject,
        iat: Int(Date().timeIntervalSince1970),
        tier: tier
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let payloadData = try encoder.encode(payload)
    let payloadB64 = payloadData.base64URLEncoded
    let sig = try privateKey.signature(for: Data(payloadB64.utf8))
    let sigB64 = sig.base64URLEncoded
    let serial = "OOB1-\(payloadB64).\(sigB64)"
    let encodedKey = serial.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? serial
    let magicLink = "oobrief://activate?key=\(encodedKey)"

    print("Subject:    \(subject)")
    print("Tier:       \(tier)")
    print("Serial Key: \(serial)")
    print("Magic Link: \(magicLink)")

default:
    print("""
    OO Brief Offline Ed25519 License Tool
    Usage:
      swift scripts/license_tool.swift init
      swift scripts/license_tool.swift issue "buyer@email.com"
    """)
}
