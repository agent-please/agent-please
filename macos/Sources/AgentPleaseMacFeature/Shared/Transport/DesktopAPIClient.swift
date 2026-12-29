import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession

public nonisolated struct DesktopFeatureError: Error, Equatable, LocalizedError, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public nonisolated struct DesktopAPIError: Error, LocalizedError, Sendable {
    public let statusCode: Int?
    public let body: String?
    public let message: String

    public init(statusCode: Int?, body: String?, message: String) {
        self.statusCode = statusCode
        self.body = body
        self.message = message
    }

    public var errorDescription: String? { message }
}

private nonisolated struct DesktopBearerMiddleware: ClientMiddleware {
    let tokenProvider: @Sendable () throws -> String

    @concurrent
    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @concurrent @Sendable (HTTPRequest, HTTPBody?, URL) async throws
            -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[.authorization] = "Bearer \(try tokenProvider())"
        return try await next(request, body, baseURL)
    }
}

public nonisolated struct DesktopAPIClient: Sendable {
    private let client: Client

    public init(
        configuration: DesktopAuthConfiguration = .live(),
        keychain: DesktopKeychainStore = DesktopKeychainStore(),
        session: URLSession = .shared
    ) {
        client = Client(
            serverURL: configuration.apiBaseURL,
            transport: URLSessionTransport(
                configuration: .init(session: session)
            ),
            middlewares: [
                DesktopBearerMiddleware {
                    guard
                        let credentials = try keychain.read(),
                        credentials.userId.isEmpty == false
                    else {
                        throw DesktopAPIError(
                            statusCode: nil,
                            body: nil,
                            message: "Sign in again to continue."
                        )
                    }
                    return credentials.token
                }
            ]
        )
    }

    func userTransition(
        _ request: Components.Schemas.UserTransitionRequest,
        userID: String
    ) async throws -> Components.Schemas.UserTransitionResponse {
        let output = try await client.postUserTransition(
            .init(
                path: .init(userId: userID),
                body: .json(request)
            )
        )
        switch output {
        case let .ok(response):
            return try response.body.json
        case let .default(statusCode, response):
            let error = try? response.body.json
            throw DesktopAPIError(
                statusCode: statusCode,
                body: error.map { String(describing: $0) },
                message: error?.payload.error.message
                    ?? "The Agent Please service returned HTTP \(statusCode)."
            )
        }
    }
}
