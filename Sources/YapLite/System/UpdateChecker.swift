import Foundation

struct AvailableAppUpdate: Equatable {
    let version: String
    let downloadURL: URL
    let releasePageURL: URL
    let releaseNotes: String
}

private struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }

    let tag_name: String
    let html_url: String
    let body: String?
    let draft: Bool?
    let prerelease: Bool?
    let assets: [Asset]?
}

enum UpdateChecker {
    static let releasesLatestAPIURL = URL(string: "https://api.github.com/repos/onlyoffline-org/OOBrief/releases/latest")!
    private static let lastCheckDefaultsKey = "yaplite.lastAutoUpdateCheckTimestamp"

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    static func shouldRunAutomaticCheck(now: Date = Date()) -> Bool {
        let last = UserDefaults.standard.double(forKey: lastCheckDefaultsKey)
        guard last > 0 else { return true }
        return (now.timeIntervalSince1970 - last) >= (12.0 * 3600.0)
    }

    static func checkForUpdates(manual: Bool = false) async throws -> AvailableAppUpdate? {
        if !manual && !shouldRunAutomaticCheck() {
            return nil
        }

        var request = URLRequest(url: releasesLatestAPIURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("OOBrief/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            // No GitHub release published yet
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckDefaultsKey)
            return nil
        }
        guard status >= 200 && status < 300 else {
            if manual {
                throw NSError(
                    domain: "YapLite.UpdateChecker",
                    code: status,
                    userInfo: [NSLocalizedDescriptionKey: "Update check failed (HTTP \(status))."]
                )
            }
            return nil
        }

        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckDefaultsKey)

        let release = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        if release.draft == true || release.prerelease == true {
            return nil
        }

        let remoteClean = normalizeVersion(release.tag_name)
        let localClean = normalizeVersion(currentVersion)

        guard isVersion(remoteClean, newerThan: localClean),
              let pageURL = URL(string: release.html_url)
        else {
            return nil
        }

        let dmgAssetURL = release.assets?
            .first(where: { $0.name.lowercased().hasSuffix(".dmg") })
            .flatMap { URL(string: $0.browser_download_url) }

        return AvailableAppUpdate(
            version: remoteClean,
            downloadURL: dmgAssetURL ?? pageURL,
            releasePageURL: pageURL,
            releaseNotes: (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("v") {
            s.removeFirst()
        }
        return s
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let b = current.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb {
                return va > vb
            }
        }
        return false
    }
}
