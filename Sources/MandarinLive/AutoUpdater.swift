import Foundation
import AppKit

// MARK: - Update Models

struct UpdateReleaseInfo: Equatable {
    let version: String
    let tagName: String
    let notes: String
    let htmlURL: URL
    let dmgDownloadURL: URL?
    let zipDownloadURL: URL?
    let publishedAt: String?
    let isSourceBased: Bool
}

enum AutoUpdateState: Equatable {
    case idle
    case checking
    case upToDate(Date)
    case available(UpdateReleaseInfo)
    case downloading(String)
    case installing(String)
    case error(String)

    var hasAvailableUpdate: Bool {
        if case .available = self { return true }
        return false
    }
}

// MARK: - GitHub Auto-Updater

/// Checks GitHub (`Kiritoodomoru/MandarinLive`) for newer versions on launch or on demand,
/// and supports one-click download & install from GitHub Releases (.dmg/.zip) or local git rebuild.
@MainActor
final class AutoUpdater: ObservableObject {
    static let repoOwner = "Kiritoodomoru"
    static let repoName = "MandarinLive"

    @Published var state: AutoUpdateState = .idle
    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoCheckKey)
        }
    }
    @Published var lastCheckedAt: Date?

    private static let autoCheckKey = "MandarinLive.autoCheckUpdates"
    private static let lastCheckedKey = "MandarinLive.lastUpdateCheck"

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1.0"
    }

    var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "2"
    }

    init() {
        if UserDefaults.standard.object(forKey: Self.autoCheckKey) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = UserDefaults.standard.bool(forKey: Self.autoCheckKey)
        }
        if let ts = UserDefaults.standard.object(forKey: Self.lastCheckedKey) as? Date {
            self.lastCheckedAt = ts
        }
    }

    func scheduleLaunchCheckIfEnabled() {
        guard autoCheckEnabled else { return }
        Task { [weak self] in
            // Wait briefly after launch so startup stays snappy
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await self?.checkForUpdates(silent: true)
        }
    }

    // MARK: - Check GitHub

    func checkForUpdates(silent: Bool = false) async {
        if case .downloading = state { return }
        if case .installing = state { return }

        if !silent {
            state = .checking
        }

        // 1. Check latest GitHub Release first
        if let release = await fetchLatestGitHubRelease() {
            let now = Date()
            lastCheckedAt = now
            UserDefaults.standard.set(now, forKey: Self.lastCheckedKey)

            if Self.isVersion(release.version, newerThan: currentVersion) {
                state = .available(release)
            } else if !silent {
                state = .upToDate(now)
            }
            return
        }

        // 2. Fallback: check Resources/Info.plist on `main` branch
        do {
            let remoteVersion = try await fetchMainBranchVersion()
            let now = Date()
            lastCheckedAt = now
            UserDefaults.standard.set(now, forKey: Self.lastCheckedKey)

            if Self.isVersion(remoteVersion, newerThan: currentVersion) {
                let repoURL = URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)")!
                let info = UpdateReleaseInfo(
                    version: remoteVersion,
                    tagName: "v\(remoteVersion)",
                    notes: "A newer version (\(remoteVersion)) is available on the main branch of \(Self.repoOwner)/\(Self.repoName).",
                    htmlURL: repoURL,
                    dmgDownloadURL: nil,
                    zipDownloadURL: nil,
                    publishedAt: nil,
                    isSourceBased: true
                )
                state = .available(info)
            } else if !silent {
                state = .upToDate(now)
            }
        } catch {
            if !silent {
                state = .error("Update check failed: \(error.localizedDescription)")
            }
        }
    }

    private func fetchLatestGitHubRelease() async -> UpdateReleaseInfo? {
        guard let url = URL(string: "https://api.github.com/repos/\(Self.repoOwner)/\(Self.repoName)/releases/latest") else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MandarinLive/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String else {
            return nil
        }

        let cleanVersion = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let notes = (json["body"] as? String) ?? ""
        let htmlURLString = (json["html_url"] as? String) ?? "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases"
        let htmlURL = URL(string: htmlURLString) ?? URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)")!
        let publishedAt = json["published_at"] as? String

        var dmgURL: URL?
        var zipURL: URL?
        if let assets = json["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let name = (asset["name"] as? String)?.lowercased(),
                      let dl = asset["browser_download_url"] as? String,
                      let dlURL = URL(string: dl) else { continue }
                if name.hasSuffix(".dmg") && dmgURL == nil {
                    dmgURL = dlURL
                } else if name.hasSuffix(".zip") && zipURL == nil {
                    zipURL = dlURL
                }
            }
        }

        return UpdateReleaseInfo(
            version: cleanVersion,
            tagName: tagName,
            notes: notes,
            htmlURL: htmlURL,
            dmgDownloadURL: dmgURL,
            zipDownloadURL: zipURL,
            publishedAt: publishedAt,
            isSourceBased: false
        )
    }

    private func fetchMainBranchVersion() async throws -> String {
        guard let url = URL(string: "https://raw.githubusercontent.com/\(Self.repoOwner)/\(Self.repoName)/main/Resources/Info.plist") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard let version = plist?["CFBundleShortVersionString"] as? String else {
            throw URLError(.cannotParseResponse)
        }
        return version
    }

    // MARK: - Download & Install Update

    func installUpdate(_ release: UpdateReleaseInfo) async {
        if let dmgURL = release.dmgDownloadURL {
            await installFromDMG(dmgURL, version: release.version)
            return
        }
        if let zipURL = release.zipDownloadURL {
            await installFromZIP(zipURL, version: release.version)
            return
        }
        if let repoDir = detectLocalGitRepo() {
            await updateFromLocalGitRepo(repoDir)
            return
        }
        NSWorkspace.shared.open(release.htmlURL)
    }

    private func installFromDMG(_ url: URL, version: String) async {
        state = .downloading("Downloading MandarinLive \(version)…")
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MandarinLiveUpdate-\(UUID().uuidString)")
        let dmgPath = tempDir.appendingPathComponent("MandarinLive.dmg")
        let mountDir = tempDir.appendingPathComponent("mount")

        do {
            try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
            let (downloadedURL, response) = try await URLSession.shared.download(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            try FileManager.default.moveItem(at: downloadedURL, to: dmgPath)

            state = .installing("Mounting disk image…")
            try await runProcess("/usr/bin/hdiutil", arguments: ["attach", dmgPath.path, "-nobrowse", "-quiet", "-mountpoint", mountDir.path])
            defer {
                Task.detached {
                    _ = try? await Self.runProcessDetached("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet", "-force"])
                    try? FileManager.default.removeItem(at: tempDir)
                }
            }

            let sourceApp = mountDir.appendingPathComponent("MandarinLive.app")
            guard FileManager.default.fileExists(atPath: sourceApp.path) else {
                throw NSError(domain: "AutoUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: "MandarinLive.app not found inside DMG."])
            }

            try await replaceAppAndRelaunch(with: sourceApp)
        } catch {
            state = .error("Update install failed: \(error.localizedDescription)")
        }
    }

    private func installFromZIP(_ url: URL, version: String) async {
        state = .downloading("Downloading MandarinLive \(version)…")
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MandarinLiveUpdate-\(UUID().uuidString)")
        let zipPath = tempDir.appendingPathComponent("MandarinLive.zip")
        let extractDir = tempDir.appendingPathComponent("extracted")

        do {
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let (downloadedURL, response) = try await URLSession.shared.download(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            try FileManager.default.moveItem(at: downloadedURL, to: zipPath)

            state = .installing("Extracting update…")
            try await runProcess("/usr/bin/ditto", arguments: ["-xk", zipPath.path, extractDir.path])

            let sourceApp = extractDir.appendingPathComponent("MandarinLive.app")
            guard FileManager.default.fileExists(atPath: sourceApp.path) else {
                throw NSError(domain: "AutoUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "MandarinLive.app not found inside ZIP."])
            }

            try await replaceAppAndRelaunch(with: sourceApp)
        } catch {
            state = .error("Update install failed: \(error.localizedDescription)")
        }
    }

    private func updateFromLocalGitRepo(_ repoDir: URL) async {
        state = .downloading("Pulling latest version from Git…")
        do {
            try await runProcess("/usr/bin/git", arguments: ["-C", repoDir.path, "pull", "--ff-only"])
            state = .installing("Rebuilding MandarinLive.app…")
            let buildScript = repoDir.appendingPathComponent("build_app.sh")
            try await runProcess("/bin/bash", arguments: [buildScript.path])
            let builtApp = repoDir.appendingPathComponent("build/MandarinLive.app")
            try await replaceAppAndRelaunch(with: builtApp)
        } catch {
            state = .error("Git update failed: \(error.localizedDescription)")
        }
    }

    private func replaceAppAndRelaunch(with newAppURL: URL) async throws {
        state = .installing("Installing updated MandarinLive.app…")

        let targetURL: URL
        if Bundle.main.bundleURL.pathExtension == "app",
           FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) {
            targetURL = Bundle.main.bundleURL
        } else {
            targetURL = URL(fileURLWithPath: "/Applications/MandarinLive.app")
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let stagingCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("MandarinLive-staging-\(UUID().uuidString).app")
        try FileManager.default.copyItem(at: newAppURL, to: stagingCopy)

        // Detached shell script waits for this process to quit, replaces the .app bundle, and reopens it.
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "\(targetURL.path)"
        mv "\(stagingCopy.path)" "\(targetURL.path)"
        open "\(targetURL.path)"
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", script]
        try proc.run()

        NSApp.terminate(nil)
    }

    private func detectLocalGitRepo() -> URL? {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity/scratch/MandarinLive"),
            Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        ]
        for dir in candidates {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path),
               FileManager.default.fileExists(atPath: dir.appendingPathComponent("build_app.sh").path) {
                return dir
            }
        }
        return nil
    }

    private func runProcess(_ executable: String, arguments: [String]) async throws {
        try await Self.runProcessDetached(executable, arguments: arguments)
    }

    private static func runProcessDetached(_ executable: String, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                let errPipe = Pipe()
                proc.standardError = errPipe
                proc.standardOutput = FileHandle.nullDevice
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Exit code \(proc.terminationStatus)"
                        continuation.resume(throwing: NSError(domain: "AutoUpdater", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errMsg]))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - SemVer Comparison

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let b = current.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }
}
