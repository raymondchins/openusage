import Foundation

struct CustomGatewayUsageClient: Sendable {
    var http: any HTTPClient = URLSessionHTTPClient()

    /// Only these fixed read-only tools are called; no inference, search, or account mutation.
    func fetch(_ gateway: CustomGateway, apiKey: String, tool: String? = nil) async throws -> Data {
        let body = try tool.map {
            try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": $0, "arguments": [:]]
            ])
        }
        let response = try await http.send(HTTPRequest(
            method: tool == nil ? "GET" : "POST", url: URL(string: gateway.endpoint)!,
            headers: ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json",
                      "Accept": "application/json, text/event-stream"], body: body, timeout: 15))
        guard (200..<300).contains(response.statusCode) else {
            throw CustomGatewayError.requestFailed(response.statusCode)
        }
        return response.body
    }
}
