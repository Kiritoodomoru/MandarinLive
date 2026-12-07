import Foundation
import SwiftUI

// MARK: - Local Ollama Model Metadata

struct LocalOllamaModel: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let sizeBytes: Int64
    let parameterSize: String?
    let quantizationLevel: String?
    let family: String?
    let modifiedAt: String?

    var isQwen: Bool {
        name.lowercased().contains("qwen") || (family?.lowercased().contains("qwen") ?? false)
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var summaryBadge: String {
        var parts: [String] = [formattedSize]
        if let param = parameterSize, !param.isEmpty {
            parts.append(param)
        }
        if let quant = quantizationLevel, !quant.isEmpty {
            parts.append(quant)
        }
        return parts.joined(separator: " · ")
    }
}

enum OllamaServerStatus: Equatable {
    case checking
    case running
    case starting
    case stopped
    case notInstalled
    case error(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .checking: return "Checking Ollama…"
        case .running: return "Ollama Running"
        case .starting: return "Starting Ollama…"
        case .stopped: return "Ollama Stopped"
        case .notInstalled: return "Ollama Not Found"
        case .error(let msg): return "Error: \(msg)"
        }
    }

    var color: Color {
        switch self {
        case .running: return .green
        case .checking, .starting: return .orange
        case .stopped: return .secondary
        case .notInstalled, .error: return .red
        }
    }
}

// MARK: - Local Qwen / Ollama Manager

/// Manages locally downloaded Ollama models (such as `qwen3:4b`) directly inside MandarinLive:
/// detects the Ollama binary, checks server status, auto-starts `ollama serve` if needed,
/// discovers installed models, and preloads/unloads models in memory for low-latency inference.
@MainActor
final class LocalQwenManager: ObservableObject {
    @Published var status: OllamaServerStatus = .checking
    @Published var installedModels: [LocalOllamaModel] = []
    @Published var loadedModelNames: Set<String> = []
    @Published var ollamaBinaryPath: String?
    @Published var isBusy: Bool = false
    @Published var statusMessage: String?

    @Published var autoStartOllama: Bool {
        didSet {
            UserDefaults.standard.set(autoStartOllama, forKey: Self.autoStartKey)
        }
    }

    @Published var autoShutdownOllama: Bool {
        didSet {
            UserDefaults.standard.set(autoShutdownOllama, forKey: Self.autoShutdownKey)
        }
    }

    private static let autoStartKey = "MandarinLive.autoStartOllama"
    private static let autoShutdownKey = "MandarinLive.autoShutdownOllama"
    private var managedProcess: Process?

    init() {
        if UserDefaults.standard.object(forKey: Self.autoStartKey) == nil {
            self.autoStartOllama = true
        } else {
            self.autoStartOllama = UserDefaults.standard.bool(forKey: Self.autoStartKey)
        }
        if UserDefaults.standard.object(forKey: Self.autoShutdownKey) == nil {
            self.autoShutdownOllama = true
        } else {
            self.autoShutdownOllama = UserDefaults.standard.bool(forKey: Self.autoShutdownKey)
        }
        self.ollamaBinaryPath = Self.findOllamaBinary()
    }

    deinit {
        if let proc = managedProcess, proc.isRunning {
            proc.terminate()
        }
    }

    // MARK: - Binary & Endpoint Helpers

    nonisolated static func findOllamaBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama",
            "/usr/bin/ollama"
        ]
        let fm = FileManager.default
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// Converts an OpenAI-style baseURL (e.g. `http://localhost:11434/v1`) to Ollama's native host URL (`http://127.0.0.1:11434`).
    nonisolated static func ollamaHostURL(from baseURL: String) -> String {
        var cleaned = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleaned.hasSuffix("/v1") {
            cleaned = String(cleaned.dropLast(3))
        }
        if cleaned.isEmpty {
            cleaned = "http://127.0.0.1:11434"
        }
        return cleaned.replacingOccurrences(of: "://localhost", with: "://127.0.0.1")
    }

    /// Best locally installed Qwen model (prefers `qwen3:4b`, then any `qwen*`, then any model).
    var preferredQwenModel: String? {
        if let exact = installedModels.first(where: { $0.name == "qwen3:4b" }) {
            return exact.name
        }
        if let qwen = installedModels.first(where: { $0.isQwen }) {
            return qwen.name
        }
        return installedModels.first?.name
    }

    func isModelInstalled(_ modelName: String) -> Bool {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return installedModels.contains(where: { $0.name == trimmed })
    }

    func isModelLoaded(_ modelName: String) -> Bool {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return loadedModelNames.contains(trimmed)
    }

    // MARK: - Refresh Status & Models

    func refreshStatus(baseURL: String = "http://127.0.0.1:11434") async {
        ollamaBinaryPath = Self.findOllamaBinary()
        let host = Self.ollamaHostURL(from: baseURL)

        guard let tagsURL = URL(string: "\(host)/api/tags") else {
            status = .error("Invalid Ollama URL")
            return
        }

        var request = URLRequest(url: tagsURL, timeoutInterval: 3.0)
        request.httpMethod = "GET"

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                status = ollamaBinaryPath == nil ? .notInstalled : .stopped
                installedModels = []
                loadedModelNames = []
                return
            }

            let parsedModels = Self.parseTagsResponse(data)
            installedModels = parsedModels
            status = .running
            await refreshRunningModels(host: host)
        } catch {
            status = ollamaBinaryPath == nil ? .notInstalled : .stopped
            loadedModelNames = []
            // Still scan ~/.ollama/models/manifests offline if Ollama server is stopped
            if installedModels.isEmpty {
                installedModels = Self.scanLocalOllamaManifests()
            }
        }
    }

    private func refreshRunningModels(host: String) async {
        guard let psURL = URL(string: "\(host)/api/ps") else { return }
        var request = URLRequest(url: psURL, timeoutInterval: 2.5)
        request.httpMethod = "GET"
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            loadedModelNames = []
            return
        }
        let names = models.compactMap { $0["name"] as? String }
        loadedModelNames = Set(names)
    }

    // MARK: - Start / Ensure Running

    @discardableResult
    func ensureRunning(baseURL: String = "http://127.0.0.1:11434") async -> Bool {
        await refreshStatus(baseURL: baseURL)
        if status.isRunning {
            return true
        }
        guard autoStartOllama else { return false }
        return await startOllamaServer(baseURL: baseURL)
    }

    @discardableResult
    func startOllamaServer(baseURL: String = "http://127.0.0.1:11434") async -> Bool {
        ollamaBinaryPath = Self.findOllamaBinary()
        guard let binary = ollamaBinaryPath else {
            status = .notInstalled
            statusMessage = "Ollama not found. Install via `brew install ollama` or ollama.com."
            return false
        }

        status = .starting
        statusMessage = "Starting local Ollama server…"
        isBusy = true
        defer { isBusy = false }

        // If we don't already have a running managed process, spawn `ollama serve`
        if managedProcess?.isRunning != true {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["serve"]
            var env = ProcessInfo.processInfo.environment
            env["OLLAMA_KEEP_ALIVE"] = "5m"
            process.environment = env
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                managedProcess = process
            } catch {
                status = .error("Failed to start Ollama: \(error.localizedDescription)")
                statusMessage = "Could not start Ollama: \(error.localizedDescription)"
                return false
            }
        }

        // Poll until Ollama responds (up to 10 seconds)
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await refreshStatus(baseURL: baseURL)
            if status.isRunning {
                statusMessage = "Local Ollama server is running (\(installedModels.count) model(s) ready)."
                return true
            }
        }

        status = .error("Ollama did not respond on port 11434")
        statusMessage = "Ollama took too long to start. Try running `ollama serve` in Terminal."
        return false
    }

    func stopManagedServerIfNeeded() {
        if let proc = managedProcess, proc.isRunning {
            proc.terminate()
            managedProcess = nil
            status = .stopped
            loadedModelNames = []
            statusMessage = "Stopped MandarinLive-managed Ollama server."
        }
    }

    /// Gracefully unloads active models and shuts down Ollama so it doesn't stay awake when unused.
    func shutdownOllama(baseURL: String = "http://127.0.0.1:11434") async {
        isBusy = true
        defer { isBusy = false }

        // 1. Unload any models currently loaded in memory
        if status.isRunning {
            let loaded = Array(loadedModelNames)
            for modelName in loaded {
                await unloadModel(modelName, baseURL: baseURL)
            }
        }

        // 2. Terminate managed process if we spawned it
        if let proc = managedProcess, proc.isRunning {
            proc.terminate()
            managedProcess = nil
        }

        // 3. Shut down any running `ollama` daemon process cleanly
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                Self.terminateOllamaProcessesSync()
                continuation.resume()
            }
        }

        loadedModelNames = []
        status = ollamaBinaryPath == nil ? .notInstalled : .stopped
        statusMessage = "Ollama shut down to save memory."
    }

    /// Synchronous shutdown used during `NSApplication.willTerminateNotification` so Ollama always exits when MandarinLive closes.
    func shutdownOllamaOnAppQuit() {
        guard autoShutdownOllama else {
            if let proc = managedProcess, proc.isRunning {
                proc.terminate()
                managedProcess = nil
            }
            return
        }
        if let proc = managedProcess, proc.isRunning {
            proc.terminate()
            managedProcess = nil
        }
        Self.terminateOllamaProcessesSync()
    }

    nonisolated private static func terminateOllamaProcessesSync() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-TERM", "-x", "ollama"]
        pkill.standardOutput = FileHandle.nullDevice
        pkill.standardError = FileHandle.nullDevice
        try? pkill.run()
        pkill.waitUntilExit()
    }

    // MARK: - Warm Up (Preload) & Unload Model

    /// Preloads the selected Qwen model into memory so live translation & speech refinement respond instantly.
    @discardableResult
    func warmUpModel(_ modelName: String, baseURL: String = "http://127.0.0.1:11434") async -> Bool {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        isBusy = true
        statusMessage = "Loading \(trimmed) into local memory…"
        defer { isBusy = false }

        if !status.isRunning {
            let started = await startOllamaServer(baseURL: baseURL)
            guard started else { return false }
        }

        let host = Self.ollamaHostURL(from: baseURL)
        guard let url = URL(string: "\(host)/api/chat") else { return false }

        var request = URLRequest(url: url, timeoutInterval: 45.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": trimmed,
            "messages": [],
            "keep_alive": "15m"
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                await refreshStatus(baseURL: baseURL)
                statusMessage = "\(trimmed) is loaded and ready in local memory."
                return true
            } else {
                statusMessage = "Could not load \(trimmed). Check that it is installed in Ollama."
                return false
            }
        } catch {
            statusMessage = "Warm-up failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Unloads a model from memory (`keep_alive: 0`) to reclaim RAM.
    func unloadModel(_ modelName: String, baseURL: String = "http://127.0.0.1:11434") async {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, status.isRunning else { return }

        isBusy = true
        defer { isBusy = false }

        let host = Self.ollamaHostURL(from: baseURL)
        guard let url = URL(string: "\(host)/api/chat") else { return }

        var request = URLRequest(url: url, timeoutInterval: 10.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": trimmed,
            "messages": [],
            "keep_alive": 0
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        _ = try? await URLSession.shared.data(for: request)
        await refreshStatus(baseURL: baseURL)
        statusMessage = "Unloaded \(trimmed) from memory."
    }

    // MARK: - Parsers

    private static func parseTagsResponse(_ data: Data) -> [LocalOllamaModel] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawModels = json["models"] as? [[String: Any]] else {
            return []
        }

        let models: [LocalOllamaModel] = rawModels.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let size = (item["size"] as? NSNumber)?.int64Value ?? 0
            let modifiedAt = item["modified_at"] as? String
            let details = item["details"] as? [String: Any]
            let paramSize = details?["parameter_size"] as? String
            let quant = details?["quantization_level"] as? String
            let family = details?["family"] as? String
            return LocalOllamaModel(
                name: name,
                sizeBytes: size,
                parameterSize: paramSize,
                quantizationLevel: quant,
                family: family,
                modifiedAt: modifiedAt
            )
        }

        // Put Qwen models first, then alphabetical
        return models.sorted { lhs, rhs in
            if lhs.isQwen != rhs.isQwen {
                return lhs.isQwen
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Fallback offline discovery: scans `~/.ollama/models/manifests/registry.ollama.ai/library`
    /// so downloaded models like `qwen3:4b` are still visible even before Ollama starts.
    private static func scanLocalOllamaManifests() -> [LocalOllamaModel] {
        let libraryDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ollama/models/manifests/registry.ollama.ai/library", isDirectory: true)
        guard let modelDirs = try? FileManager.default.contentsOfDirectory(
            at: libraryDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found: [LocalOllamaModel] = []
        for dir in modelDirs {
            guard let tags = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for tagFile in tags {
                let modelName = "\(dir.lastPathComponent):\(tagFile.lastPathComponent)"
                found.append(LocalOllamaModel(
                    name: modelName,
                    sizeBytes: 0,
                    parameterSize: nil,
                    quantizationLevel: nil,
                    family: dir.lastPathComponent,
                    modifiedAt: nil
                ))
            }
        }
        return found.sorted { lhs, rhs in
            if lhs.isQwen != rhs.isQwen { return lhs.isQwen }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
