import Foundation

public enum MiMoAPIError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case invalidURL(String)
    case unauthorized
    case rateLimited(retryAfterSeconds: Double?)
    case serverError(statusCode: Int, message: String)
    case timeout
    case decodingError(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Falta configurar la API Key de Xiaomi MiMo."
        case .invalidURL(let url):
            return "URL de Xiaomi MiMo inválida: \(url)"
        case .unauthorized:
            return "API Key de Xiaomi MiMo inválida o sin permisos (HTTP 401/403)."
        case .rateLimited(let retry):
            if let retry {
                return "Límite de tasa / cuota de Xiaomi MiMo alcanzado (reintentar en \(Int(retry)) s)."
            }
            return "Límite de tasa / cuota de Xiaomi MiMo alcanzado (HTTP 429)."
        case .serverError(let code, let msg):
            return "Error del servidor Xiaomi MiMo (HTTP \(code)): \(msg)"
        case .timeout:
            return "Tiempo de espera agotado llamando a Xiaomi MiMo."
        case .decodingError(let detail):
            return "Respuesta inesperada de Xiaomi MiMo: \(detail)"
        case .networkError(let detail):
            return "Error de red hacia Xiaomi MiMo: \(detail)"
        }
    }
}

public struct MiMoConnectionTestResult: Sendable {
    public let success: Bool
    public let rttMs: Double
    public let availableModels: [String]
    public let message: String

    public init(success: Bool, rttMs: Double, availableModels: [String], message: String) {
        self.success = success
        self.rttMs = rttMs
        self.availableModels = availableModels
        self.message = message
    }
}

public protocol MiMoHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse)
}

public final class URLSessionMiMoTransport: MiMoHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MiMoAPIError.networkError("Respuesta no HTTP")
        }
        return (data, http)
    }

    public func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MiMoAPIError.networkError("Respuesta no HTTP")
        }

        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, http)
    }
}

public struct MiMoAudioConfigPayload: Encodable, Sendable {
    public let format: String
    public let voice: String

    public init(format: String, voice: String) {
        self.format = format
        self.voice = voice
    }
}

public struct MiMoChatMessagePayload: Encodable, Sendable {
    public let role: String
    public let content: AnyEncodableContent

    public init(role: String, text: String) {
        self.role = role
        self.content = .string(text)
    }

    public init(role: String, parts: [ContentPart]) {
        self.role = role
        self.content = .parts(parts)
    }

    public enum AnyEncodableContent: Encodable, Sendable {
        case string(String)
        case parts([ContentPart])

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let s): try container.encode(s)
            case .parts(let p): try container.encode(p)
            }
        }
    }

    public struct ContentPart: Encodable, Sendable {
        public let type: String
        public let text: String?
        public let inputAudio: InputAudio?

        public struct InputAudio: Encodable, Sendable {
            public let data: String
            public let format: String

            public init(data: String, format: String) {
                self.data = data
                self.format = format
            }
        }

        enum CodingKeys: String, CodingKey {
            case type
            case text
            case inputAudio = "input_audio"
        }

        public static func text(_ value: String) -> ContentPart {
            ContentPart(type: "text", text: value, inputAudio: nil)
        }

        public static func audio(base64: String, format: String) -> ContentPart {
            ContentPart(type: "input_audio", text: nil, inputAudio: InputAudio(data: base64, format: format))
        }
    }
}

public struct MiMoChatRequestPayload: Encodable, Sendable {
    public let model: String
    public let messages: [MiMoChatMessagePayload]
    public let stream: Bool
    public let temperature: Double?
    public let maxTokens: Int?
    public let audio: MiMoAudioConfigPayload?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case stream
        case temperature
        case maxTokens = "max_tokens"
        case audio
    }

    public init(
        model: String,
        messages: [MiMoChatMessagePayload],
        stream: Bool,
        temperature: Double? = nil,
        maxTokens: Int? = nil,
        audio: MiMoAudioConfigPayload? = nil
    ) {
        self.model = model
        self.messages = messages
        self.stream = stream
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.audio = audio
    }
}

public final class MiMoAPIClient: Sendable {
    private let secretStore: any SecretStoring
    private let transport: any MiMoHTTPTransport
    private let settingsProvider: @Sendable () -> MiMoSettings

    public init(
        secretStore: any SecretStoring,
        transport: any MiMoHTTPTransport = URLSessionMiMoTransport(),
        settingsProvider: @escaping @Sendable () -> MiMoSettings
    ) {
        self.secretStore = secretStore
        self.transport = transport
        self.settingsProvider = settingsProvider
    }

    public func testConnection() async throws -> MiMoConnectionTestResult {
        let start = ContinuousClock.now
        let req = try buildRequest(path: "models", method: "GET", timeoutMs: 5000)
        let (data, http) = try await transport.data(for: req)
        try validateHTTPStatus(http, data: data)

        let dur = start.duration(to: .now)
        let rttMs = Double(dur.components.seconds) * 1000.0 +
            Double(dur.components.attoseconds) / 1_000_000_000_000_000.0

        var models: [String] = []
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let dataArr = json["data"] as? [[String: Any]] {
            models = dataArr.compactMap { $0["id"] as? String }
        }

        return MiMoConnectionTestResult(
            success: true,
            rttMs: rttMs,
            availableModels: models,
            message: "Conexión exitosa (\(Int(rttMs)) ms). Modelos detectados: \(models.count)."
        )
    }

    public func warmUp() async {
        _ = try? await testConnection()
    }

    public func chatCompletions(
        payload: MiMoChatRequestPayload,
        timeoutMs: Int
    ) async throws -> Data {
        let body = try JSONEncoder().encode(payload)
        var req = try buildRequest(path: "chat/completions", method: "POST", timeoutMs: timeoutMs)
        req.httpBody = body

        do {
            let (data, http) = try await transport.data(for: req)
            try validateHTTPStatus(http, data: data)
            return data
        } catch let urlErr as URLError where urlErr.code == .timedOut {
            throw MiMoAPIError.timeout
        }
    }

    public func chatCompletionsStream(
        payload: MiMoChatRequestPayload,
        timeoutMs: Int
    ) async throws -> AsyncThrowingStream<MiMoSSEEvent, Error> {
        let body = try JSONEncoder().encode(payload)
        var req = try buildRequest(path: "chat/completions", method: "POST", timeoutMs: timeoutMs)
        req.httpBody = body

        let (linesStream, http) = try await transport.lines(for: req)
        if !(200..<300).contains(http.statusCode) {
            try validateHTTPStatus(http, data: nil)
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in linesStream {
                        if Task.isCancelled { break }
                        if let event = MiMoSSEParser.parseLine(line) {
                            continuation.yield(event)
                            if event.isDone { break }
                        }
                    }
                    continuation.finish()
                } catch let urlErr as URLError where urlErr.code == .timedOut {
                    continuation.finish(throwing: MiMoAPIError.timeout)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func buildRequest(path: String, method: String, timeoutMs: Int) throws -> URLRequest {
        let settings = settingsProvider()
        guard let apiKey = try secretStore.loadAPIKey(), !apiKey.isEmpty else {
            throw MiMoAPIError.missingAPIKey
        }

        let cleanBase = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let urlString = "\(cleanBase)/\(path)"
        guard let url = URL(string: urlString) else {
            throw MiMoAPIError.invalidURL(urlString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = Double(max(500, timeoutMs)) / 1000.0
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if settings.sendAlternateApiKeyHeader {
            request.setValue(apiKey, forHTTPHeaderField: "api-key")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func validateHTTPStatus(_ http: HTTPURLResponse, data: Data?) throws {
        guard !(200..<300).contains(http.statusCode) else { return }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw MiMoAPIError.unauthorized
        }
        if http.statusCode == 429 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            throw MiMoAPIError.rateLimited(retryAfterSeconds: retryAfter)
        }
        let bodyMsg = data.flatMap { String(data: $0, encoding: .utf8) } ?? "Sin detalle"
        throw MiMoAPIError.serverError(statusCode: http.statusCode, message: bodyMsg)
    }
}
