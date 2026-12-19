import Darwin
import Foundation

public enum LocalVoiceServerState: Equatable, Sendable {
    case notInstalled
    case installing(String)
    case stopped
    case starting
    case running(modelLoaded: Bool)
    case error(String)

    public var displayName: String {
        switch self {
        case .notInstalled: return "No instalado"
        case .installing(let detail): return "Instalando: \(detail)"
        case .stopped: return "Detenido"
        case .starting: return "Iniciando servidor MLX..."
        case .running(let loaded): return loaded ? "Listo en Apple M4" : "Activo (modelo en espera)"
        case .error(let msg): return "Error: \(msg)"
        }
    }

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

public actor LocalVoiceServerManager {
    private var serverProcess: Process?
    private let session: URLSession
    private let warmupSession: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 3
        self.session = URLSession(configuration: config)

        let warmupConfig = URLSessionConfiguration.default
        warmupConfig.timeoutIntervalForRequest = 360
        warmupConfig.timeoutIntervalForResource = 600
        self.warmupSession = URLSession(configuration: warmupConfig)
    }

    public nonisolated var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("MyTranslation", isDirectory: true)
    }

    public nonisolated var venvPythonURL: URL {
        if let root = Bundle.main.resourceURL?.appendingPathComponent("Offline"),
           FileManager.default.fileExists(atPath: root.path) {
            return root.appendingPathComponent("python/bin/python3.12")
        }
        return appSupportDir.appendingPathComponent("mlx-venv/bin/python", isDirectory: false)
    }

    public nonisolated func isEnvironmentInstalled() -> Bool {
        FileManager.default.isExecutableFile(atPath: venvPythonURL.path)
    }

    public nonisolated func locateServerScriptURL() -> URL? {
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("LocalVoiceServer/server.py")
            if FileManager.default.fileExists(atPath: bundled.path) {
                return bundled
            }
        }
        let workspacePaths = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/LocalVoiceServer/server.py"),
        ]
        return workspacePaths.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public nonisolated func locateSetupScriptURL() -> URL? {
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("LocalVoiceServer/setup_local_voice.sh")
            if FileManager.default.fileExists(atPath: bundled.path) {
                return bundled
            }
        }
        let workspacePaths = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("scripts/setup_local_voice.sh"),
        ]
        return workspacePaths.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func currentStatus(port: Int) async -> LocalVoiceServerState {
        if !isEnvironmentInstalled() {
            return .notInstalled
        }
        if let health = await fetchHealth(port: port) {
            return .running(modelLoaded: health.loaded)
        }
        if let proc = serverProcess, proc.isRunning {
            return .starting
        }
        return .stopped
    }

    public func isSTTModelLoaded(port: Int) async -> Bool {
        guard let health = await fetchHealth(port: port) else { return false }
        return health.sttLoaded == true
    }

    public func installEnvironment(
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws {
        if isEnvironmentInstalled() && venvPythonURL.path.hasPrefix(Bundle.main.bundlePath + "/") {
            onLogLine("Motor integrado disponible.")
            return
        }
        guard let scriptURL = locateSetupScriptURL() else {
            throw NSError(domain: "LocalVoiceServerManager", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No se encontró el script setup_local_voice.sh."
            ])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]

        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { fh in
            let data = fh.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(whereSeparator: \.isNewline) {
                onLogLine(String(line))
            }
        }

        try process.run()

        let exitCode: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { proc in
                continuation.resume(returning: proc.terminationStatus)
            }
        }
        handle.readabilityHandler = nil

        guard exitCode == 0 else {
            throw NSError(domain: "LocalVoiceServerManager", code: Int(exitCode), userInfo: [
                NSLocalizedDescriptionKey: "Falló la instalación de mlx-audio (código \(exitCode))."
            ])
        }
    }

    public func ensureRunning(settings: LocalVoiceCloneSettings) async throws {
        guard isEnvironmentInstalled() else {
            throw NSError(domain: "LocalVoiceServerManager", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "El motor local MLX no está instalado. Instálalo en Configuración → Voces y Clonación."
            ])
        }

        if await fetchHealth(port: settings.serverPort) != nil {
            return
        }

        guard let scriptURL = locateServerScriptURL() else {
            throw NSError(domain: "LocalVoiceServerManager", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "No se encontró Resources/LocalVoiceServer/server.py."
            ])
        }

        if let existing = serverProcess, existing.isRunning {
            // Wait for already starting process
        } else {
            let proc = Process()
            proc.executableURL = venvPythonURL
            proc.arguments = ["-IB",
                scriptURL.path,
                "--host", "127.0.0.1",
                "--port", String(settings.serverPort),
                "--model", settings.modelID
            ]
            var env = ProcessInfo.processInfo.environment
            if venvPythonURL.path.hasPrefix(Bundle.main.bundlePath + "/") {
                env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
            }
            proc.environment = env
            let logFileHandle = Self.openServerLogFileHandle(in: appSupportDir)
            proc.standardOutput = logFileHandle
            proc.standardError = logFileHandle
            try proc.run()
            self.serverProcess = proc
        }

        // Wait up to 15 seconds for /health
        for _ in 0..<60 {
            try Task.checkCancellation()
            if await fetchHealth(port: settings.serverPort) != nil {
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }

        throw NSError(domain: "LocalVoiceServerManager", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "El servidor local MLX tardó demasiado en responder en el puerto \(settings.serverPort)."
        ])
    }

    public func warmUpModel(settings: LocalVoiceCloneSettings) async throws {
        try await ensureRunning(settings: settings)

        if let health = await fetchHealth(port: settings.serverPort),
           health.loaded,
           health.model == settings.modelID {
            // A busy model is already warm. Never kill an active synthesis.
            return
        }

        guard let url = URL(string: "http://127.0.0.1:\(settings.serverPort)/v1/warmup") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 360 // First run downloads Qwen3-TTS weights from HuggingFace
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model_id": settings.modelID])

        let (_, resp) = try await warmupSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "LocalVoiceServerManager", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Error precargando modelo Qwen3-TTS (HTTP \(http.statusCode))."
            ])
        }
    }

    public func warmUpSTTModel(settings: LocalVoiceCloneSettings) async throws {
        try await ensureRunning(settings: settings)

        if let health = await fetchHealth(port: settings.serverPort),
           health.sttLoaded == true,
           health.sttModel == settings.sttModelID {
            return
        }

        guard let url = URL(string: "http://127.0.0.1:\(settings.serverPort)/v1/stt/warmup") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 360 // First run downloads Parakeet TDT 0.6B v3 weights from HuggingFace
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model_id": settings.sttModelID])

        let (_, resp) = try await warmupSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "LocalVoiceServerManager", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "Error precargando Parakeet MLX (HTTP \(http.statusCode))."
            ])
        }
    }

    public func stopServer() {
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
        serverProcess = nil
    }

    private struct HealthResponse: Decodable {
        let status: String
        let model: String
        let loaded: Bool
        let busy: Bool?
        let sttModel: String?
        let sttLoaded: Bool?

        enum CodingKeys: String, CodingKey {
            case status
            case model
            case loaded
            case busy
            case sttModel = "stt_model"
            case sttLoaded = "stt_loaded"
        }
    }

    private func fetchHealth(port: Int) async -> HealthResponse? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(HealthResponse.self, from: data)
    }

    private nonisolated static func openServerLogFileHandle(in directory: URL) -> FileHandle {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let logURL = directory.appendingPathComponent("local-voice-server.log", isDirectory: false)
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logURL)
            try handle.seekToEnd()
            return handle
        } catch {
            return FileHandle.nullDevice
        }
    }
}
