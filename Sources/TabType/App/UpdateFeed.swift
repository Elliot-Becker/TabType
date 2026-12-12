import Foundation

/// Only releases with a downloadable, checksummed disk image are actionable.
/// The separate installation step still verifies the downloaded app's identity.
struct UpdateRelease: Codable, Equatable, Sendable {
    static let repository = "Elliot-Becker/TabType"
    // Include public pre-releases, which the /latest endpoint omits.
    static let feed = URL(string: "https://api.github.com/repos/\(repository)/releases")!

    let version: String
    let page: URL
    let dmg: URL
    let sha256: String

    var menuTitle: String { "Update Available · \(version)…" }

    /// Validate restored metadata just as we do a new response.
    var isValid: Bool {
        func matches(_ url: URL, _ kind: String) -> Bool {
            url.scheme == "https" && url.host?.lowercased() == "github.com" &&
                url.path.lowercased().hasPrefix("/\(Self.repository.lowercased())/releases/\(kind)/")
        }
        return matches(page, "tag") && matches(dmg, "download") && dmg.pathExtension.lowercased() == "dmg" &&
            version.range(of: #"^[0-9]+(?:\.[0-9]+)*(?:[-+][0-9a-zA-Z.-]+)?$"#, options: .regularExpression) != nil &&
            sha256.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
    }

    /// A draft or source-only release can be more recent than the newest usable build.
    static func latest(in data: Data) throws -> Self? {
        guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        var latest: Self?
        for json in entries {
            guard json["draft"] as? Bool == false,
                  let tag = json["tag_name"] as? String,
                  let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
                  let assets = json["assets"] as? [[String: Any]] else { continue }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            if let latest, !isNewer(version, than: latest.version) { continue }
            let published = sha256(inNotes: json["body"] as? String ?? "")
            for asset in assets {
                guard (asset["state"] as? String ?? "uploaded") == "uploaded",
                      let url = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)),
                      url.pathExtension.lowercased() == "dmg" else { continue }
                let checksum: String
                if let digest = (asset["digest"] as? String)?.lowercased(), digest.hasPrefix("sha256:") {
                    checksum = String(digest.dropFirst(7))
                    if let published, published != checksum { continue }
                } else if let published {
                    checksum = published
                } else { continue }
                let candidate = Self(version: version, page: page, dmg: url, sha256: checksum)
                if candidate.isValid {
                    latest = candidate
                    break
                }
            }
        }
        return latest
    }

    /// Compare numeric components, ignoring pre-release suffixes as before.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.prefix { $0 != "-" && $0 != "+" }.split(separator: ".").map { Int($0) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Accept GitHub Markdown and the plain SHA-256 line printed by release.sh.
    static func sha256(inNotes notes: String) -> String? {
        guard let range = notes.range(of: #"(?i)SHA-256\**\s*:?\s*`?([0-9a-f]{64})(?![0-9a-f])"#,
                                      options: .regularExpression) else { return nil }
        return String(notes[range].suffix(64)).lowercased()
    }
}

/// Store the last successful check and its result together, so relaunching during
/// the daily check interval keeps the menu badge. No update binary is cached.
struct UpdateHistory {
    let defaults: UserDefaults
    let currentVersion: String

    private struct Check: Codable {
        let date: Date
        let available: UpdateRelease?
    }
    private static let key = "updates.lastSuccessfulCheck"
    private static let autoKey = "checkForUpdates"

    var automatic: Bool {
        get { defaults.object(forKey: Self.autoKey) as? Bool ?? true }
        nonmutating set {
            defaults.set(newValue, forKey: Self.autoKey)
            if !newValue { defaults.removeObject(forKey: Self.key) }
        }
    }

    private var last: Check? {
        guard automatic, let data = defaults.data(forKey: Self.key),
              let check = try? JSONDecoder().decode(Check.self, from: data),
              check.available?.isValid != false else { return nil }
        return check
    }

    var available: UpdateRelease? {
        guard let release = last?.available, UpdateRelease.isNewer(release.version, than: currentVersion) else {
            return nil
        }
        return release
    }

    func isDue(at now: Date = Date()) -> Bool {
        guard automatic else { return false }
        guard let last else { return true }
        let elapsed = now.timeIntervalSince(last.date)
        return elapsed < 0 || elapsed >= 20 * 3600
    }

    func record(_ release: UpdateRelease?, at date: Date = Date()) {
        guard automatic else { return }
        defaults.set(try? JSONEncoder().encode(Check(date: date, available: release)), forKey: Self.key)
    }
}
