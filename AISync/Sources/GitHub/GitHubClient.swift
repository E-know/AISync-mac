import Foundation

struct GitHubResponse: Sendable {
    var status: Int
    var data: Data
    var headers: [String: String]
}

protocol GitHubTransport: Sendable {
    func send(_ request: URLRequest) async throws -> GitHubResponse
}

struct URLSessionGitHubTransport: GitHubTransport {
    func send(_ request: URLRequest) async throws -> GitHubResponse {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in result[String(describing: pair.key).lowercased()] = String(describing: pair.value) }
        return .init(status: response.statusCode, data: data, headers: headers)
    }
}

enum GitHubError: Error, Equatable, LocalizedError {
    case invalidResponse, missingClientID, loginRequired, insufficientScopes, authorizationDenied, deviceCodeExpired
    case api(status: Int, message: String, retryAfter: String?)
    case identityChanged, visibilityChanged, writeAccessRequired, remoteAdvanced, truncatedTree, corruptManifest, unsupportedSchema
    case unsafePath, invalidRepositoryName, confirmationRequired, creationInProgress, creationOutcomeUnknown
    case initializationNeedsReview, unrelatedRepository

    var errorDescription: String? {
        switch self {
        case .loginRequired: "GitHub 로그인이 필요합니다."
        case .missingClientID: "OAuth App 공개 client ID를 설정해야 합니다."
        case .insufficientScopes: "승인된 repo 권한이 필요합니다."
        case .authorizationDenied: "GitHub 승인이 취소되었습니다."
        case .deviceCodeExpired: "인증 코드가 만료되었습니다. 다시 로그인하세요."
        case let .api(status, message, retryAfter): "GitHub \(status): \(message)\(retryAfter.map { " (retry after \($0))" } ?? "")"
        case .identityChanged: "선택한 저장소 또는 계정의 ID가 변경되었습니다. 다시 연결하세요."
        case .visibilityChanged: "저장소 공개 범위가 변경되었습니다. 다시 연결하고 변경 사항을 확인하세요."
        case .writeAccessRequired: "이 저장소에 쓸 권한이 없거나 저장소가 보관/비활성 상태입니다."
        case .remoteAdvanced: "원격 저장소가 변경되었습니다. 변경 사항을 다시 확인하세요."
        case .truncatedTree: "원격 파일 목록이 잘려 안전하게 동기화할 수 없습니다."
        case .corruptManifest: "AISync manifest가 손상되었습니다. GitHub에서 확인하세요."
        case .unsupportedSchema: "이 manifest 버전은 지원되지 않습니다."
        case .unsafePath: "동기화 파일 경로가 안전하지 않습니다."
        case .invalidRepositoryName: "저장소 이름은 ASCII 영문, 숫자, 점, 밑줄, 하이픈 1~100자로 입력하세요."
        case .confirmationRequired: "저장소 생성 또는 초기화를 확인해야 합니다."
        case .creationInProgress: "저장소 생성 요청이 이미 진행 중입니다."
        case .creationOutcomeUnknown: "생성 결과를 확인할 수 없습니다. 다시 조회하세요."
        case .initializationNeedsReview: "초기화 이후 저장소가 변경되었습니다. 다시 확인하세요."
        case .unrelatedRepository: "AISync 저장소가 아닙니다. 기존 파일은 유지됩니다."
        case .invalidResponse: "GitHub 응답을 확인할 수 없습니다."
        }
    }
}

struct GitHubClient: Sendable {
    let transport: any GitHubTransport
    let token: @Sendable () async throws -> String
    let refresh: (@Sendable () async throws -> String)?
    init(transport: any GitHubTransport = URLSessionGitHubTransport(), token: @escaping @Sendable () async throws -> String, refresh: (@Sendable () async throws -> String)? = nil) {
        self.transport = transport; self.token = token; self.refresh = refresh
    }
    func request(_ method: String, path: String, body: Data? = nil) async throws -> GitHubResponse {
        let accessToken = try await token()
        var result = try await send(method, path: path, body: body, accessToken: accessToken)
        if result.status == 401, let refresh { result = try await send(method, path: path, body: body, accessToken: refresh()) }
        guard (200..<300).contains(result.status) else {
            let message = (try? JSONDecoder().decode(APIMessage.self, from: result.data).message) ?? "Request failed"
            throw GitHubError.api(status: result.status, message: message, retryAfter: result.headers["retry-after"])
        }
        return result
    }
    private func send(_ method: String, path: String, body: Data?, accessToken: String) async throws -> GitHubResponse {
        try Task.checkCancellation()
        guard let url = URL(string: "https://api.github.com" + path), url.host == "api.github.com" else { throw GitHubError.unsafePath }
        var request = URLRequest(url: url)
        request.httpMethod = method; request.httpBody = body
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return try await transport.send(request)
    }
    func decode<T: Decodable>(_ type: T.Type, method: String = "GET", path: String, body: Data? = nil) async throws -> T {
        try JSONDecoder().decode(type, from: await request(method, path: path, body: body).data)
    }
    static func component(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }
    static func json(_ value: some Encodable) throws -> Data { try JSONEncoder().encode(value) }
}
private struct APIMessage: Decodable { let message: String }
