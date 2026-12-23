import AppKit
import Combine
import CryptoKit
import Foundation
import Security

/// Semantic Version (SemVer 2.0.0) parser and comparator supporting prerelease tags
/// such as `v0.1.0-rc.12` and stable tags such as `v0.2.0`.
public struct AppVersion: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip optional +build metadata per SemVer 2.0.0.
        if let plus = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plus])
        }
        guard !trimmed.isEmpty else { return nil }

        let corePart: Substring
        let prereleaseParts: [String]
        if let dash = trimmed.firstIndex(of: "-") {
            corePart = trimmed[..<dash]
            let preRaw = trimmed[trimmed.index(after: dash)...]
            guard !preRaw.isEmpty else { return nil }
            let split = preRaw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !split.isEmpty, split.allSatisfy({ !$0.isEmpty }) else { return nil }
            prereleaseParts = split
        } else {
            corePart = trimmed[...]
            prereleaseParts = []
        }

        let numbers = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 2 || numbers.count == 3 else { return nil }
        guard let major = Int(numbers[0]), major >= 0,
              let minor = Int(numbers[1]), minor >= 0 else { return nil }
        let patch: Int
        if numbers.count == 3 {
            guard let parsed = Int(numbers[2]), parsed >= 0 else { return nil }
            patch = parsed
        } else {
            patch = 0
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prereleaseParts
    }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : "\(core)-\(prerelease.joined(separator: "."))"
    }

    public var tagString: String { "v\(description)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // SemVer 2.0.0 §11.3: a normal version has higher precedence than a prerelease.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<count {
            let a = lhs.prerelease[index]
            let b = rhs.prerelease[index]
            if a == b { continue }
            let aInt = Int(a)
            let bInt = Int(b)
            switch (aInt, bInt) {
            case let (x?, y?):
                return x < y
            case (_?, nil):
                // Numeric identifiers always have lower precedence than non-numeric.
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return a < b
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    public static func current(from bundle: Bundle = .main) -> AppVersion {
        if let raw = bundle.object(forInfoDictionaryKey: "ClipDeckReleaseVersion") as? String,
           let parsed = AppVersion(raw) {
            return parsed
        }
        if let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let parsed = AppVersion(short) {
            return parsed
        }
        return AppVersion(major: 0, minor: 1, patch: 0)
    }

    public static func buildNumber(from bundle: Bundle = .main) -> String? {
        guard let value = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}

/// Metadata for a GitHub Release published for ClipDeck.
public struct UpdateRelease: Equatable, Sendable {
    public struct Asset: Equatable, Sendable {
        public let name: String
        public let downloadURL: URL
        /// GitHub REST API asset URL (`https://api.github.com/repos/.../releases/assets/{id}`),
        /// required for authenticated downloads from private repositories.
        public let apiURL: URL?
        public let size: Int64

        public init(name: String, downloadURL: URL, apiURL: URL? = nil, size: Int64) {
            self.name = name
            self.downloadURL = downloadURL
            self.apiURL = apiURL
            self.size = size
        }

        /// Returns the appropriate endpoint for downloading this asset given whether
        /// the request carries a GitHub auth token.
        public func resolvedDownloadURL(authenticated: Bool) -> URL {
            if authenticated, let apiURL { return apiURL }
            return downloadURL
        }
    }

    public let tagName: String
    public let version: AppVersion
    public let name: String
    public let notes: String
    public let isPrerelease: Bool
    public let publishedAt: Date?
    public let htmlURL: URL
    public let zipAsset: Asset?
    public let dmgAsset: Asset?
    public let checksumAsset: Asset?

    public init(
        tagName: String,
        version: AppVersion,
        name: String,
        notes: String,
        isPrerelease: Bool,
        publishedAt: Date?,
        htmlURL: URL,
        zipAsset: Asset?,
        dmgAsset: Asset?,
        checksumAsset: Asset?
    ) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.notes = notes
        self.isPrerelease = isPrerelease
        self.publishedAt = publishedAt
        self.htmlURL = htmlURL
        self.zipAsset = zipAsset
        self.dmgAsset = dmgAsset
        self.checksumAsset = checksumAsset
    }

    /// Automatic in-app installation requires both a macOS ZIP archive and a SHA256SUMS manifest.
    public var supportsInAppInstall: Bool {
        zipAsset != nil && checksumAsset != nil
    }
}

public enum UpdateSelection: Equatable, Sendable {
    case updateAvailable(UpdateRelease)
    case upToDate(hasOnlyPrereleases: Bool)
}

public enum UpdateCheckInterval: Int, CaseIterable, Identifiable, Sendable {
    case daily = 86_400
    case weekly = 604_800

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .daily: return "每天"
        case .weekly: return "每周"
        }
    }

    public var timeInterval: TimeInterval { TimeInterval(rawValue) }
}

public enum UpdateAuthSource: Equatable, Sendable {
    case none
    case keychainToken
    case ghCLI
}

public enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(hasOnlyPrereleases: Bool)
    case available(UpdateRelease)
    case downloading(release: UpdateRelease, bytesWritten: Int64, totalBytes: Int64)
    case verifying(release: UpdateRelease)
    case readyToInstall(release: UpdateRelease, stagedAppURL: URL, workDirectory: URL)
    case installing(release: UpdateRelease)
    case failed(message: String, release: UpdateRelease?)
}

/// Checks GitHub Releases for newer ClipDeck versions, downloads and SHA-256 verifies
/// the universal macOS archive, and safely replaces the running `.app` bundle on relaunch.
/// Supports both public repositories (unauthenticated) and private repositories (Keychain PAT
/// or automatic local `gh` CLI token fallback).
@MainActor
public final class UpdateService: ObservableObject {
    public static let defaultRepository = "xiaoyx1107/clipboard-manager"

    private static let autoCheckKey = "updateAutomaticallyCheck"
    private static let checkIntervalKey = "updateCheckInterval"
    private static let includePrereleasesKey = "updateIncludePrereleases"
    private static let lastCheckedAtKey = "updateLastCheckedAt"
    private static let hasStoredTokenKey = "updateHasStoredGitHubToken"

    private nonisolated static let keychainService = "com.clipdeck.app.github-update-token"
    private nonisolated static let keychainAccount = "github-token"

    @Published public private(set) var state: UpdateState = .idle
    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var hasStoredToken: Bool
    @Published public private(set) var lastAuthSource: UpdateAuthSource = .none

    @Published public var automaticallyChecksForUpdates: Bool {
        didSet {
            defaults.set(automaticallyChecksForUpdates, forKey: Self.autoCheckKey)
            if automaticallyChecksForUpdates {
                schedulePeriodicCheckIfNeeded()
            }
        }
    }

    @Published public var checkInterval: UpdateCheckInterval {
        didSet {
            defaults.set(checkInterval.rawValue, forKey: Self.checkIntervalKey)
        }
    }

    @Published public var includePrereleases: Bool {
        didSet {
            defaults.set(includePrereleases, forKey: Self.includePrereleasesKey)
            if oldValue != includePrereleases {
                reevaluateCachedReleasesIfIdle()
            }
        }
    }

    public let currentVersion: AppVersion
    public let buildNumber: String?
    public let repository: String
    public let bundleURL: URL
    public let bundleIdentifier: String

    private let defaults: UserDefaults
    private var cachedReleases: [UpdateRelease]?
    private var lastETag: String?
    /// Active session token resolved during the last successful check (Keychain or `gh`).
    private var activeAuthToken: String?
    private var checkTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var periodicTimer: Timer?
    private var activeWorkDirectory: URL?

    public init(
        currentVersion: AppVersion? = nil,
        buildNumber: String? = nil,
        repository: String? = nil,
        bundleURL: URL? = nil,
        bundleIdentifier: String? = nil,
        defaults: UserDefaults = .standard
    ) {
        let resolvedVersion = currentVersion ?? AppVersion.current()
        self.currentVersion = resolvedVersion
        self.buildNumber = buildNumber ?? AppVersion.buildNumber()
        let plistRepo = (Bundle.main.object(forInfoDictionaryKey: "ClipDeckGitHubRepository") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.repository = (repository?.isEmpty == false ? repository : nil)
            ?? (plistRepo?.isEmpty == false ? plistRepo : nil)
            ?? Self.defaultRepository
        self.bundleURL = bundleURL ?? Bundle.main.bundleURL
        self.bundleIdentifier = bundleIdentifier ?? Bundle.main.bundleIdentifier ?? "com.clipdeck.app"
        self.defaults = defaults

        if defaults.object(forKey: Self.autoCheckKey) != nil {
            self.automaticallyChecksForUpdates = defaults.bool(forKey: Self.autoCheckKey)
        } else {
            self.automaticallyChecksForUpdates = true
        }

        let storedInterval = defaults.integer(forKey: Self.checkIntervalKey)
        self.checkInterval = UpdateCheckInterval(rawValue: storedInterval) ?? .daily

        if defaults.object(forKey: Self.includePrereleasesKey) != nil {
            self.includePrereleases = defaults.bool(forKey: Self.includePrereleasesKey)
        } else {
            self.includePrereleases = resolvedVersion.isPrerelease
        }

        self.lastCheckedAt = defaults.object(forKey: Self.lastCheckedAtKey) as? Date
        self.hasStoredToken = defaults.bool(forKey: Self.hasStoredTokenKey)
    }

    deinit {
        periodicTimer?.invalidate()
        startupTask?.cancel()
        checkTask?.cancel()
        downloadTask?.cancel()
    }

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")
            ?? URL(string: "https://github.com")!
    }

    public var availableUpdate: UpdateRelease? {
        switch state {
        case .available(let release),
             .downloading(let release, _, _),
             .verifying(let release),
             .readyToInstall(let release, _, _),
             .installing(let release):
            return release
        case .failed(_, let release):
            return release
        case .idle, .checking, .upToDate:
            return nil
        }
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }

    public var installEligibility: (allowed: Bool, reason: String?) {
        Self.canReplaceRunningBundle(at: bundleURL)
    }

    public var isGitHubCLIAvailable: Bool {
        Self.findGitHubCLIPath() != nil
    }

    // MARK: - Token management (Keychain + optional `gh` CLI import)

    @discardableResult
    public func saveGitHubToken(_ rawToken: String) -> Bool {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearGitHubToken()
            return true
        }
        guard Self.writeKeychainToken(trimmed) else { return false }
        hasStoredToken = true
        defaults.set(true, forKey: Self.hasStoredTokenKey)
        activeAuthToken = trimmed
        lastAuthSource = .keychainToken
        lastETag = nil
        return true
    }

    public func clearGitHubToken() {
        Self.deleteKeychainToken()
        hasStoredToken = false
        defaults.set(false, forKey: Self.hasStoredTokenKey)
        activeAuthToken = nil
        lastAuthSource = .none
        lastETag = nil
    }

    /// Reads the currently authenticated token from local `gh` CLI and stores it in Keychain,
    /// then immediately checks for updates.
    public func importTokenFromGitHubCLI() {
        guard !isBusy else { return }
        Task { [weak self] in
            let token = await Task.detached(priority: .userInitiated) {
                Self.readGitHubCLIToken()
            }.value
            guard let self else { return }
            guard let token, !token.isEmpty else {
                self.state = .failed(
                    message: "未能从本机 gh CLI 读取登录凭据。请确认已运行过 `gh auth login`，或在下方手动粘贴 GitHub Token。",
                    release: self.availableUpdate
                )
                return
            }
            if self.saveGitHubToken(token) {
                self.checkForUpdates(userInitiated: true)
            }
        }
    }

    // MARK: - Scheduling

    public func startPeriodicChecks() {
        periodicTimer?.invalidate()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePeriodicCheckIfNeeded()
            }
        }
        startupTask?.cancel()
        startupTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.schedulePeriodicCheckIfNeeded()
        }
    }

    private func schedulePeriodicCheckIfNeeded() {
        guard automaticallyChecksForUpdates, !isBusy else { return }
        if case .readyToInstall = state { return }
        if let lastCheckedAt, Date().timeIntervalSince(lastCheckedAt) < checkInterval.timeInterval {
            return
        }
        checkForUpdates(userInitiated: false)
    }

    // MARK: - Check GitHub Releases

    public func checkForUpdates(userInitiated: Bool) {
        guard !isBusy else { return }
        if case .readyToInstall = state, !userInitiated { return }
        if case .readyToInstall = state, userInitiated {
            cleanupActiveWorkDirectory()
        }

        state = .checking
        let repo = repository
        let version = currentVersion
        let etag = lastETag
        let shouldReadKeychain = hasStoredToken
        let existingMemoryToken = activeAuthToken
        let existingSource = lastAuthSource

        checkTask?.cancel()
        checkTask = Task { [weak self] in
            do {
                let userAgent = "ClipDeck/\(version.description)"
                var resolvedToken: String? = existingMemoryToken
                var resolvedSource: UpdateAuthSource = existingSource
                if resolvedToken == nil, shouldReadKeychain {
                    resolvedToken = await Task.detached(priority: .userInitiated) {
                        Self.readKeychainToken()
                    }.value
                    resolvedSource = resolvedToken != nil ? .keychainToken : .none
                }

                let result: FetchResult
                do {
                    result = try await Self.fetchGitHubReleases(
                        repository: repo,
                        userAgent: userAgent,
                        etag: etag,
                        authToken: resolvedToken
                    )
                } catch let err as UpdateError where err.isRepositoryNotAccessible && resolvedToken == nil {
                    // Private GitHub repos return 404 to unauthenticated requests.
                    // Seamlessly fall back to the user's local `gh auth token` if logged in.
                    if let cliToken = await Task.detached(priority: .userInitiated, operation: {
                        Self.readGitHubCLIToken()
                    }).value, !cliToken.isEmpty {
                        resolvedToken = cliToken
                        resolvedSource = .ghCLI
                        result = try await Self.fetchGitHubReleases(
                            repository: repo,
                            userAgent: userAgent,
                            etag: nil,
                            authToken: cliToken
                        )
                    } else {
                        throw err
                    }
                }

                guard let self, !Task.isCancelled else { return }
                self.activeAuthToken = resolvedToken
                self.lastAuthSource = resolvedToken != nil ? resolvedSource : .none

                let releases: [UpdateRelease]
                switch result {
                case .fetched(let fetched, let newETag):
                    self.cachedReleases = fetched
                    self.lastETag = newETag
                    releases = fetched
                case .notModified:
                    releases = self.cachedReleases ?? []
                }

                let now = Date()
                self.lastCheckedAt = now
                self.defaults.set(now, forKey: Self.lastCheckedAtKey)
                self.applySelection(from: releases, includePrereleases: self.includePrereleases)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                if userInitiated {
                    self.state = .failed(message: Self.userFacingErrorMessage(for: error), release: nil)
                } else {
                    self.state = .idle
                }
            }
        }
    }

    private func reevaluateCachedReleasesIfIdle() {
        guard let cachedReleases else { return }
        switch state {
        case .idle, .upToDate, .available:
            applySelection(from: cachedReleases, includePrereleases: includePrereleases)
        default:
            break
        }
    }

    private func applySelection(from releases: [UpdateRelease], includePrereleases: Bool) {
        switch Self.selectLatestRelease(
            from: releases,
            currentVersion: currentVersion,
            includePrereleases: includePrereleases
        ) {
        case .updateAvailable(let release):
            state = .available(release)
        case .upToDate(let hasOnlyPrereleases):
            state = .upToDate(hasOnlyPrereleases: hasOnlyPrereleases)
        }
    }

    // MARK: - Download, verify, and install

    public func downloadUpdate(_ release: UpdateRelease) {
        guard !isBusy else { return }
        let eligibility = installEligibility
        guard eligibility.allowed else {
            state = .failed(
                message: eligibility.reason ?? "当前安装位置不支持自动更新，请前往 GitHub 手动下载。",
                release: release
            )
            return
        }
        guard let zipAsset = release.zipAsset, let checksumAsset = release.checksumAsset else {
            state = .failed(
                message: "该发布版本缺少自动更新所需的压缩包或校验文件，请前往 GitHub 手动下载。",
                release: release
            )
            return
        }
        let token = activeAuthToken
        let isAuthenticated = token != nil
        let zipURL = zipAsset.resolvedDownloadURL(authenticated: isAuthenticated)
        let checksumURL = checksumAsset.resolvedDownloadURL(authenticated: isAuthenticated)

        guard zipURL.scheme?.lowercased() == "https",
              checksumURL.scheme?.lowercased() == "https" else {
            state = .failed(message: "更新包地址不安全，已取消下载。", release: release)
            return
        }

        cleanupActiveWorkDirectory()
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipdeck-update-\(UUID().uuidString)", isDirectory: true)
        activeWorkDirectory = workDir
        state = .downloading(release: release, bytesWritten: 0, totalBytes: zipAsset.size)

        let expectedBundleID = bundleIdentifier
        let userAgent = "ClipDeck/\(currentVersion.description)"

        downloadTask?.cancel()
        downloadTask = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

                // 1. Download SHA256SUMS manifest first (tiny file).
                let checksumData = try await Self.downloadSmallData(
                    from: checksumURL,
                    userAgent: userAgent,
                    authToken: token
                )
                guard let checksumText = String(data: checksumData, encoding: .utf8) else {
                    throw UpdateError.invalidChecksumManifest
                }
                let checksums = Self.parseSHA256Sums(checksumText)
                guard let expectedHash = checksums[zipAsset.name] else {
                    throw UpdateError.missingChecksumEntry(zipAsset.name)
                }

                // 2. Stream ZIP archive to disk with determinate progress.
                let zipDestination = workDir.appendingPathComponent(zipAsset.name)
                try await Self.downloadFile(
                    from: zipURL,
                    to: zipDestination,
                    userAgent: userAgent,
                    authToken: token
                ) { [weak self] written, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading = self.state {
                            let resolvedTotal = total > 0 ? total : zipAsset.size
                            self.state = .downloading(release: release, bytesWritten: written, totalBytes: resolvedTotal)
                        }
                    }
                }

                guard let self, !Task.isCancelled else { return }
                self.state = .verifying(release: release)

                // 3. Verify SHA-256, extract via ditto, and verify bundle ID + code signature off-main.
                let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
                let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                    guard try Self.verifySHA256(of: zipDestination, expectedHex: expectedHash) else {
                        throw UpdateError.checksumMismatch
                    }
                    try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
                    try Self.runTool("/usr/bin/ditto", arguments: ["-xk", zipDestination.path, extractDir.path])

                    guard let appURL = Self.findAppBundle(in: extractDir) else {
                        throw UpdateError.appBundleNotFound
                    }
                    guard let extractedBundle = Bundle(url: appURL),
                          extractedBundle.bundleIdentifier == expectedBundleID else {
                        throw UpdateError.bundleIdentifierMismatch
                    }
                    try Self.runTool("/usr/bin/codesign", arguments: ["--verify", "--strict", appURL.path])
                    return appURL
                }.value

                guard !Task.isCancelled else { return }
                self.state = .readyToInstall(release: release, stagedAppURL: stagedAppURL, workDirectory: workDir)
            } catch is CancellationError {
                self?.cleanupActiveWorkDirectory()
                if let self {
                    self.state = .available(release)
                }
            } catch {
                self?.cleanupActiveWorkDirectory()
                self?.state = .failed(message: Self.userFacingErrorMessage(for: error), release: release)
            }
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        cleanupActiveWorkDirectory()
        if let release = availableUpdate {
            state = .available(release)
        } else {
            state = .idle
        }
    }

    public func dismissPreparedUpdate() {
        cleanupActiveWorkDirectory()
        if case .readyToInstall(let release, _, _) = state {
            state = .available(release)
        }
    }

    public func installPreparedUpdate() {
        guard case .readyToInstall(let release, let stagedAppURL, let workDir) = state else { return }
        let eligibility = installEligibility
        guard eligibility.allowed else {
            state = .failed(
                message: eligibility.reason ?? "当前安装位置不可写，请前往 GitHub 手动更新。",
                release: release
            )
            return
        }

        state = .installing(release: release)
        let targetAppURL = bundleURL
        let parentDir = targetAppURL.deletingLastPathComponent()
        let pid = ProcessInfo.processInfo.processIdentifier
        let siblingStagedURL = parentDir.appendingPathComponent(".ClipDeck-update-\(pid).app", isDirectory: true)
        let siblingBackupURL = parentDir.appendingPathComponent(".ClipDeck-backup-\(pid).app", isDirectory: true)

        Task { [weak self] in
            do {
                // Copy into the target directory while ClipDeck is still running to verify
                // write permissions and guarantee an atomic same-volume `mv` after quit.
                try await Task.detached(priority: .userInitiated) {
                    try? FileManager.default.removeItem(at: siblingStagedURL)
                    try Self.runTool("/usr/bin/ditto", arguments: [stagedAppURL.path, siblingStagedURL.path])
                }.value

                guard let self else { return }
                try Self.launchReplacementScript(
                    pid: pid,
                    targetApp: targetAppURL,
                    stagedApp: siblingStagedURL,
                    backupApp: siblingBackupURL,
                    workDirectory: workDir
                )
                // Hand ownership of workDir to the replacement script before terminating.
                self.activeWorkDirectory = nil
                NSApp.terminate(nil)
            } catch {
                try? FileManager.default.removeItem(at: siblingStagedURL)
                self?.state = .failed(message: Self.userFacingErrorMessage(for: error), release: release)
            }
        }
    }

    public func openReleasePage(_ release: UpdateRelease? = nil) {
        NSWorkspace.shared.open(release?.htmlURL ?? releasesPageURL)
    }

    public func openDMGDownload(_ release: UpdateRelease) {
        NSWorkspace.shared.open(release.dmgAsset?.downloadURL ?? release.htmlURL)
    }

    public func cleanupOnTerminate() {
        if case .installing = state { return }
        cleanupActiveWorkDirectory()
    }

    private func cleanupActiveWorkDirectory() {
        if let dir = activeWorkDirectory {
            try? FileManager.default.removeItem(at: dir)
            activeWorkDirectory = nil
        }
    }

    // MARK: - Pure parsing, selection, and validation (tested by ClipDeckChecks)

    public nonisolated static func selectLatestRelease(
        from releases: [UpdateRelease],
        currentVersion: AppVersion,
        includePrereleases: Bool
    ) -> UpdateSelection {
        let eligible = releases.filter { release in
            if includePrereleases { return true }
            return !release.isPrerelease && !release.version.isPrerelease
        }
        if let newest = eligible.max(by: { $0.version < $1.version }), newest.version > currentVersion {
            return .updateAvailable(newest)
        }
        let hasOnlyPrereleases = !includePrereleases && eligible.isEmpty && !releases.isEmpty
        return .upToDate(hasOnlyPrereleases: hasOnlyPrereleases)
    }

    public nonisolated static func parseGitHubReleases(data: Data) throws -> [UpdateRelease] {
        struct RawAsset: Decodable {
            let name: String
            let url: String?
            let browser_download_url: String
            let size: Int64
        }
        struct RawRelease: Decodable {
            let tag_name: String
            let name: String?
            let body: String?
            let draft: Bool
            let prerelease: Bool
            let html_url: String
            let published_at: String?
            let assets: [RawAsset]
        }

        let rawReleases = try JSONDecoder().decode([RawRelease].self, from: data)
        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        var result: [UpdateRelease] = []
        for raw in rawReleases where !raw.draft {
            guard let version = AppVersion(raw.tag_name),
                  let htmlURL = URL(string: raw.html_url) else {
                continue
            }
            let assets: [UpdateRelease.Asset] = raw.assets.compactMap { asset in
                guard let url = URL(string: asset.browser_download_url) else { return nil }
                let apiURL = asset.url.flatMap(URL.init(string:))
                return UpdateRelease.Asset(name: asset.name, downloadURL: url, apiURL: apiURL, size: asset.size)
            }
            let zipAsset = assets.first { $0.name.lowercased().hasSuffix(".zip") }
            let dmgAsset = assets.first { $0.name.lowercased().hasSuffix(".dmg") }
            let checksumAsset = assets.first { $0.name.uppercased() == "SHA256SUMS" }
            let publishedAt = raw.published_at.flatMap { isoWithFractional.date(from: $0) ?? isoPlain.date(from: $0) }
            let displayName = (raw.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? "ClipDeck \(raw.tag_name)"

            result.append(UpdateRelease(
                tagName: raw.tag_name,
                version: version,
                name: displayName,
                notes: (raw.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                isPrerelease: raw.prerelease || version.isPrerelease,
                publishedAt: publishedAt,
                htmlURL: htmlURL,
                zipAsset: zipAsset,
                dmgAsset: dmgAsset,
                checksumAsset: checksumAsset
            ))
        }
        return result
    }

    public nonisolated static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let splitIdx = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let hash = String(line[..<splitIdx]).lowercased()
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { continue }
            var filename = String(line[splitIdx...]).trimmingCharacters(in: .whitespaces)
            if filename.hasPrefix("*") { filename.removeFirst() }
            if filename.hasPrefix("./") { filename.removeFirst(2) }
            guard !filename.isEmpty else { continue }
            result[filename] = hash
        }
        return result
    }

    public nonisolated static func verifySHA256(of fileURL: URL, expectedHex: String) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return digest == expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public nonisolated static func canReplaceRunningBundle(at bundleURL: URL) -> (allowed: Bool, reason: String?) {
        let path = bundleURL.path
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return (false, "当前为开发/命令行运行模式，请前往 GitHub 手动下载安装或在本地重新构建。")
        }
        if path.contains("/AppTranslocation/") {
            return (false, "应用正从系统隔离路径运行，请先将 ClipDeck 移至「应用程序」文件夹后再使用自动更新。")
        }
        if path.hasPrefix("/Volumes/") {
            return (false, "应用正从磁盘映像运行，请先将 ClipDeck 拖入「应用程序」文件夹后再使用自动更新。")
        }
        let parent = bundleURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            return (false, "当前账户没有写入「\(parent.path)」的权限，请前往 GitHub 手动下载更新。")
        }
        return (true, nil)
    }

    /// Strips sensitive GitHub API headers when a redirect crosses to another host
    /// (such as `objects.githubusercontent.com`), preventing S3 400 errors and token leaks.
    public nonisolated static func sanitizedRedirectRequest(
        from originalURL: URL?,
        to newRequest: URLRequest
    ) -> URLRequest {
        guard originalURL?.host?.lowercased() != newRequest.url?.host?.lowercased() else {
            return newRequest
        }
        var cleaned = newRequest
        cleaned.setValue(nil, forHTTPHeaderField: "Authorization")
        cleaned.setValue(nil, forHTTPHeaderField: "Accept")
        cleaned.setValue(nil, forHTTPHeaderField: "X-GitHub-Api-Version")
        return cleaned
    }

    // MARK: - Keychain & local `gh` CLI helpers

    private nonisolated static func writeKeychainToken(_ token: String) -> Bool {
        let data = Data(token.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData] = data
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private nonisolated static func readKeychainToken() -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: keychainAccount,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return token?.isEmpty == false ? token : nil
    }

    private nonisolated static func deleteKeychainToken() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private nonisolated static func findGitHubCLIPath() -> String? {
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private nonisolated static func readGitHubCLIToken() -> String? {
        guard let ghPath = findGitHubCLIPath() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ghPath)
        process.arguments = ["auth", "token"]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return token?.isEmpty == false ? token : nil
    }

    // MARK: - Networking & process helpers

    private enum FetchResult {
        case fetched([UpdateRelease], etag: String?)
        case notModified
    }

    private enum UpdateError: LocalizedError {
        case rateLimited
        case repositoryNotFound(authenticated: Bool)
        case unauthorized
        case httpStatus(Int)
        case invalidChecksumManifest
        case missingChecksumEntry(String)
        case checksumMismatch
        case appBundleNotFound
        case bundleIdentifierMismatch
        case commandFailed(String, Int32)

        var isRepositoryNotAccessible: Bool {
            switch self {
            case .repositoryNotFound, .unauthorized:
                return true
            default:
                return false
            }
        }

        var errorDescription: String? {
            switch self {
            case .rateLimited:
                return "GitHub API 请求过于频繁，请稍后再试，或前往 Release 页面手动查看。"
            case .repositoryNotFound(let authenticated):
                if authenticated {
                    return "无法访问 GitHub 仓库（HTTP 404），请确认 Token 具备该仓库的只读权限（Contents: Read）。"
                }
                return "无法访问仓库（HTTP 404）：该仓库为私有仓库，请在下方配置只读 GitHub Token（或先在本机登录 gh CLI），也可将仓库设为公开。"
            case .unauthorized:
                return "GitHub 访问凭据无效或已过期（HTTP 401），请在下方重新配置 Token。"
            case .httpStatus(let code):
                return "GitHub 返回了异常状态（HTTP \(code)），请稍后再试。"
            case .invalidChecksumManifest:
                return "无法解析 SHA256SUMS 校验文件，已取消自动安装。"
            case .missingChecksumEntry(let name):
                return "校验文件中缺少 \(name) 的摘要记录，已取消自动安装。"
            case .checksumMismatch:
                return "安装包 SHA-256 校验失败，文件可能已损坏，已取消安装。"
            case .appBundleNotFound:
                return "更新压缩包中未找到 ClipDeck.app。"
            case .bundleIdentifierMismatch:
                return "更新包的应用标识（Bundle ID）与当前应用不匹配，已拒绝安装。"
            case .commandFailed(let tool, let code):
                return "准备更新失败（\(tool) 退出码 \(code)），请尝试前往 GitHub 手动下载。"
            }
        }
    }

    private nonisolated static func fetchGitHubReleases(
        repository: String,
        userAgent: String,
        etag: String?,
        authToken: String?
    ) async throws -> FetchResult {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 304 {
            return .notModified
        }
        if http.statusCode == 401 {
            throw UpdateError.unauthorized
        }
        if http.statusCode == 404 {
            throw UpdateError.repositoryNotFound(authenticated: authToken != nil)
        }
        if http.statusCode == 403 || http.statusCode == 429,
           http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
            throw UpdateError.rateLimited
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.httpStatus(http.statusCode)
        }
        let releases = try parseGitHubReleases(data: data)
        return .fetched(releases, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    private nonisolated static func downloadSmallData(
        from url: URL,
        userAgent: String,
        authToken: String?
    ) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        let redirectDelegate = RedirectSanitizingDelegate()
        let (data, response) = try await URLSession.shared.data(for: request, delegate: redirectDelegate)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 { throw UpdateError.unauthorized }
            if http.statusCode == 404 { throw UpdateError.repositoryNotFound(authenticated: authToken != nil) }
            throw UpdateError.httpStatus(http.statusCode)
        }
        return data
    }

    private nonisolated static func downloadFile(
        from url: URL,
        to destination: URL,
        userAgent: String,
        authToken: String?,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }

        let delegate = DownloadTaskBridge(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(continuation: continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private nonisolated static func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            if let direct = items.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return direct
            }
            for item in items {
                let nested = item.appendingPathComponent("ClipDeck.app", isDirectory: true)
                if fm.fileExists(atPath: nested.path) {
                    return nested
                }
            }
        }
        return nil
    }

    private nonisolated static func runTool(_ launchPath: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.commandFailed(URL(fileURLWithPath: launchPath).lastPathComponent, process.terminationStatus)
        }
    }

    /// Launches a detached POSIX shell script that waits for the current process to exit,
    /// atomically swaps the staged `.app` into place (with automatic rollback on failure),
    /// removes temporary files, and relaunches ClipDeck.
    private nonisolated static func launchReplacementScript(
        pid: Int32,
        targetApp: URL,
        stagedApp: URL,
        backupApp: URL,
        workDirectory: URL
    ) throws {
        let script = """
        pid="$1"
        target="$2"
        staged="$3"
        backup="$4"
        workdir="$5"

        i=0
        while [ "$i" -lt 150 ]; do
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
            i=$((i + 1))
        done

        if ! mv "$target" "$backup"; then
            rm -rf "$staged" "$workdir"
            exit 1
        fi

        if ! mv "$staged" "$target"; then
            mv "$backup" "$target" 2>/dev/null || true
            rm -rf "$staged" "$workdir"
            exit 1
        fi

        rm -rf "$backup" "$workdir"
        /usr/bin/open "$target" >/dev/null 2>&1 || true
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", script, "clipdeck-updater",
            String(pid),
            targetApp.path,
            stagedApp.path,
            backupApp.path,
            workDirectory.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private nonisolated static func userFacingErrorMessage(for error: Error) -> String {
        if let updateError = error as? UpdateError, let description = updateError.errorDescription {
            return description
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "无法连接到 GitHub，请检查网络连接或代理设置。"
            case .timedOut:
                return "连接 GitHub 超时，请稍后重试。"
            default:
                return "网络请求失败：\(urlError.localizedDescription)"
            }
        }
        return error.localizedDescription
    }
}

private final class RedirectSanitizingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(
            UpdateService.sanitizedRedirectRequest(from: task.originalRequest?.url, to: request)
        )
    }
}

private final class DownloadTaskBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var pendingResult: Result<Void, Error>?
    private var moved = false
    private var moveError: Error?

    init(destination: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if let pending = pendingResult {
            pendingResult = nil
            lock.unlock()
            resume(continuation, with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        if let cont = continuation {
            continuation = nil
            lock.unlock()
            resume(cont, with: result)
            return
        }
        if pendingResult == nil {
            pendingResult = result
        }
        lock.unlock()
    }

    private func resume(_ continuation: CheckedContinuation<Void, Error>, with result: Result<Void, Error>) {
        switch result {
        case .success: continuation.resume()
        case .failure(let error): continuation.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(
            UpdateService.sanitizedRedirectRequest(from: task.originalRequest?.url, to: request)
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.lock()
            moveError = URLError(.badServerResponse)
            lock.unlock()
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            lock.lock()
            moved = true
            lock.unlock()
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as? URLError)?.code == .cancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(error))
            }
            return
        }
        lock.lock()
        let didMove = moved
        let capturedError = moveError
        lock.unlock()
        if let capturedError {
            finish(.failure(capturedError))
        } else if didMove {
            finish(.success(()))
        } else {
            finish(.failure(URLError(.cannotCreateFile)))
        }
    }
}
