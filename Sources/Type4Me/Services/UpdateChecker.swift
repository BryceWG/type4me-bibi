import Foundation

// MARK: - Models

struct UpdateInfo: Codable, Equatable, Identifiable {
    let version: String
    let date: String
    let notes: String
    let cloudDmgURL: String?
    let cloudDmgSize: Int64?
    let cloudDmgSHA256: String?
    let localDmgURL: String?
    let localDmgSize: Int64?
    let localDmgSHA256: String?

    var id: String { version }

    enum CodingKeys: String, CodingKey {
        case version, date, notes
        case cloudDmgURL = "cloud_dmg_url"
        case cloudDmgSize = "cloud_dmg_size"
        case cloudDmgSHA256 = "cloud_dmg_sha256"
        case localDmgURL = "local_dmg_url"
        case localDmgSize = "local_dmg_size"
        case localDmgSHA256 = "local_dmg_sha256"
    }

    init(
        version: String,
        date: String,
        notes: String,
        cloudDmgURL: String? = nil,
        cloudDmgSize: Int64? = nil,
        cloudDmgSHA256: String? = nil,
        localDmgURL: String? = nil,
        localDmgSize: Int64? = nil,
        localDmgSHA256: String? = nil
    ) {
        self.version = version
        self.date = date
        self.notes = notes
        self.cloudDmgURL = cloudDmgURL
        self.cloudDmgSize = cloudDmgSize
        self.cloudDmgSHA256 = cloudDmgSHA256
        self.localDmgURL = localDmgURL
        self.localDmgSize = localDmgSize
        self.localDmgSHA256 = localDmgSHA256
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        date = try c.decode(String.self, forKey: .date)
        notes = try c.decode(String.self, forKey: .notes)
        cloudDmgURL = try c.decodeIfPresent(String.self, forKey: .cloudDmgURL)
        cloudDmgSize = Self.size(in: c, forKey: .cloudDmgSize)
        cloudDmgSHA256 = try c.decodeIfPresent(String.self, forKey: .cloudDmgSHA256)
        localDmgURL = try c.decodeIfPresent(String.self, forKey: .localDmgURL)
        localDmgSize = Self.size(in: c, forKey: .localDmgSize)
        localDmgSHA256 = try c.decodeIfPresent(String.self, forKey: .localDmgSHA256)
    }

    /// Anything else is a mistake in `updates.json`.
    static let plausibleSizes: ClosedRange<Int64> = 1...10_000_000_000

    /// A size that does not fit becomes an implausible one, so that a mistake in one
    /// release does not hide the others.
    private static func size(in container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Int64? {
        do { return try container.decodeIfPresent(Int64.self, forKey: key) } catch { return -1 }
    }

    /// Resolved cloud DMG download URL (explicit or fallback from version).
    var resolvedDmgURL: URL {
        downloadURL(isLocalInstallation: false)
    }

    func downloadURL(isLocalInstallation: Bool) -> URL {
        if isLocalInstallation {
            if let urlStr = localDmgURL, let url = URL(string: urlStr) { return url }
            return Self.releaseAssetURL(version: version, suffix: "local-apple-silicon")
        }
        if let urlStr = cloudDmgURL, let url = URL(string: urlStr) { return url }
        return Self.releaseAssetURL(version: version, suffix: "cloud")
    }

    func dmgSHA256(isLocalInstallation: Bool) -> String? {
        isLocalInstallation ? localDmgSHA256 : cloudDmgSHA256
    }

    func dmgSize(isLocalInstallation: Bool) -> Int64? {
        isLocalInstallation ? localDmgSize : cloudDmgSize
    }

    /// Human-readable download size (e.g. "23.5 MB")
    var formattedSize: String? {
        formattedSize(isLocalInstallation: false)
    }

    func formattedSize(isLocalInstallation: Bool) -> String? {
        let size = dmgSize(isLocalInstallation: isLocalInstallation)
        guard let size, Self.plausibleSizes.contains(size) else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    private static func releaseAssetURL(version: String, suffix: String) -> URL {
        URL(string: "https://github.com/BryceWG/type4me-bibi/releases/download/v\(version)-bibi/Type4Me-BiBi-v\(version)-bibi-\(suffix).dmg")!
    }
}

struct UpdateManifest: Codable {
    let latest: String
    let releases: [UpdateInfo]
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let size: Int64
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let publishedAt: String?
    let body: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease
        case publishedAt = "published_at"
        case body, assets
    }
}

// MARK: - Update Checker

@MainActor
final class UpdateChecker {

    static let shared = UpdateChecker()

    private let url: URL
    private let defaults: UserDefaults
    private let currentVersion: String
    private let availableUpdatesKey = "tf_bibi_availableUpdates"
    private let checkIntervalKey = "tf_bibi_lastUpdateCheck"
    private let seenVersionKey = "tf_bibi_lastSeenVersion"
    private let checkInterval: TimeInterval = 24 * 60 * 60 // 24 hours
    private var timer: Timer?

    init(
        url: URL = URL(string: "https://api.github.com/repos/BryceWG/type4me-bibi/releases?per_page=10")!,
        defaults: UserDefaults = .standard,
        currentVersion: String = AppUpdater.currentVersion
    ) {
        self.url = url
        self.defaults = defaults
        self.currentVersion = currentVersion
    }

    // MARK: - Public

    /// Start periodic checking: immediate check + 24h timer.
    func startPeriodicChecking(appState: AppState) {
        restoreAvailableUpdates(appState: appState)
        Task {
            await check(appState: appState)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.check(appState: appState)
            }
        }
    }

    /// Manual check (always fetches, ignores cooldown).
    func checkNow(appState: AppState) async {
        await fetch(appState: appState)
    }

    /// Mark the latest available version as "seen" so the red badge clears.
    func markAsSeen(appState: AppState) {
        guard let latest = appState.availableUpdates.first else { return }
        defaults.set(latest.version, forKey: seenVersionKey)
        appState.hasUnseenUpdate = false
    }

    var lastSeenVersion: String {
        defaults.string(forKey: seenVersionKey) ?? currentVersion
    }

    // MARK: - Private

    /// Check with 24h cooldown.
    private func check(appState: AppState) async {
        let lastCheck = defaults.double(forKey: checkIntervalKey)
        let now = Date().timeIntervalSince1970
        if lastCheck > 0 && (now - lastCheck) < checkInterval {
            return
        }
        await fetch(appState: appState)
    }

    private func fetch(appState: AppState) async {
        appState.isCheckingUpdate = true
        defer { appState.isCheckingUpdate = false }

        do {
            var request = URLRequest(url: url)
            if url.host == "api.github.com" {
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("Type4Me-BiBi/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let releases = try Self.decodeReleases(from: data)
            defaults.set(Date().timeIntervalSince1970, forKey: checkIntervalKey)

            show(releases, appState: appState)
            // Keep the latest one even when it is this version: if the update is
            // undone, the previous version still knows about it.
            let latest = releases.max { compareVersions($1.version, isGreaterThan: $0.version) }
            let found = appState.availableUpdates.isEmpty ? [latest].compactMap { $0 } : appState.availableUpdates
            defaults.set(try JSONEncoder().encode(found), forKey: availableUpdatesKey)
            appState.lastUpdateCheck = Date()
        } catch {
            NSLog("[UpdateChecker] fetch failed: \(error)")
        }
    }

    /// Decodes either the upstream `updates.json` manifest format or a GitHub Releases API array
    /// from the BiBi fork (`vX.Y.Z-bibi` / `vX.Y.Z-bibi.N`).
    nonisolated static func decodeReleases(from data: Data) throws -> [UpdateInfo] {
        let decoder = JSONDecoder()
        if let manifest = try? decoder.decode(UpdateManifest.self, from: data) {
            return manifest.releases
        }
        let githubReleases = try decoder.decode([GitHubRelease].self, from: data)
        return githubReleases.compactMap { release -> UpdateInfo? in
            guard !release.draft, !release.prerelease,
                  let version = parseBiBiVersion(fromTag: release.tagName)
            else { return nil }
            let dmgAsset = preferredDmgAsset(in: release.assets)
            let date = release.publishedAt.map { String($0.prefix(10)) } ?? ""
            return UpdateInfo(
                version: version,
                date: date,
                notes: release.body ?? "",
                cloudDmgURL: dmgAsset?.browserDownloadURL,
                cloudDmgSize: dmgAsset?.size
            )
        }
    }

    nonisolated static func parseBiBiVersion(fromTag tag: String) -> String? {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutPrefix = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        guard let marker = withoutPrefix.range(of: "-bibi") else { return nil }
        let base = String(withoutPrefix[..<marker.lowerBound])
        let suffix = String(withoutPrefix[marker.upperBound...])
        guard base.range(of: #"^[0-9]+(\.[0-9]+)+$"#, options: .regularExpression) != nil else {
            return nil
        }
        if suffix.isEmpty {
            return base
        }
        if suffix.hasPrefix(".") {
            let build = String(suffix.dropFirst())
            if build.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil {
                return "\(base).\(build)"
            }
        }
        return nil
    }

    private nonisolated static func preferredDmgAsset(in assets: [GitHubRelease.Asset]) -> GitHubRelease.Asset? {
        let dmgs = assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        #if arch(arm64)
        let preferredSuffixes = ["-arm64.dmg", "-universal.dmg"]
        #else
        let preferredSuffixes = ["-x86_64.dmg", "-universal.dmg"]
        #endif
        for suffix in preferredSuffixes {
            if let match = dmgs.first(where: { $0.name.lowercased().hasSuffix(suffix) }) {
                return match
            }
        }
        return dmgs.first
    }

    /// The cooldown can skip the check at launch, so what the last one found has
    /// to come from disk.
    func restoreAvailableUpdates(appState: AppState) {
        guard let data = defaults.data(forKey: availableUpdatesKey),
              let releases = try? JSONDecoder().decode([UpdateInfo].self, from: data)
        else { return }
        show(releases, appState: appState)
    }

    private func show(_ releases: [UpdateInfo], appState: AppState) {
        let newer = releases
            // The version becomes part of file names and URLs.
            .filter { $0.version.range(of: #"^[0-9]+(\.[0-9]+)+$"#, options: .regularExpression) != nil }
            .filter { compareVersions($0.version, isGreaterThan: currentVersion) }
            .sorted { compareVersions($0.version, isGreaterThan: $1.version) }
        appState.availableUpdates = newer
        appState.hasUnseenUpdate = newer.first
            .map { compareVersions($0.version, isGreaterThan: lastSeenVersion) } ?? false
    }

    /// Semantic version comparison: "1.2.0" > "1.1.0"
    private func compareVersions(_ a: String, isGreaterThan b: String) -> Bool {
        let partsA = a.split(separator: ".").compactMap { Int($0) }
        let partsB = b.split(separator: ".").compactMap { Int($0) }
        let count = max(partsA.count, partsB.count)
        for i in 0..<count {
            let va = i < partsA.count ? partsA[i] : 0
            let vb = i < partsB.count ? partsB[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }
}
