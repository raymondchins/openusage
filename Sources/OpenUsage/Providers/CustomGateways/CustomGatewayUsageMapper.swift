import Foundation

enum CustomGatewayUsageMapper {
    static func vercel(_ data: Data) throws -> [MetricLine] {
        guard let object = ProviderParse.jsonObject(data),
              let balance = ProviderParse.number(object["balance"]), balance.isFinite,
              let used = ProviderParse.number(object["total_used"]), used.isFinite else {
            throw CustomGatewayError.invalidResponse
        }
        var lines: [MetricLine] = [.values(label: "Balance", values: [.init(number: balance, kind: .dollars)]),
                                  .values(label: "Total Used", values: [.init(number: used, kind: .dollars)])]
        // The credits endpoint exposes balance and lifetime used, not purchased credits.
        // Their sum is the accounted credit total, including any promotional credits.
        let total = balance + used
        if balance >= 0, used >= 0, total.isFinite, total > 0 {
            lines.append(.progress(label: "Credits", used: used, limit: total, format: .dollars))
        }
        return lines
    }

    /// `GET /user/balance`: amounts are decimal strings per currency. Only USD maps to dollars; a
    /// CNY-only account keeps its currency label rather than being mislabeled as dollars.
    static func deepseek(_ data: Data) throws -> (isAvailable: Bool, lines: [MetricLine]) {
        guard let object = ProviderParse.jsonObject(data),
              let isAvailable = object["is_available"] as? Bool,
              let infos = object["balance_infos"] as? [[String: Any]],
              let info = infos.first(where: { $0["currency"] as? String == "USD" }) ?? infos.first,
              let currency = info["currency"] as? String else { throw CustomGatewayError.invalidResponse }
        func value(_ key: String) throws -> MetricValue {
            guard let number = ProviderParse.number(info[key]), number.isFinite else {
                throw CustomGatewayError.invalidResponse
            }
            return currency == "USD" ? .init(number: number, kind: .dollars)
                : .init(number: number, kind: .count, label: currency)
        }
        return (isAvailable, [
            .values(label: "Balance", values: [try value("total_balance")]),
            .values(label: "Topped Up Balance", values: [try value("topped_up_balance")]),
            .values(label: "Granted Balance", values: [try value("granted_balance")])
        ])
    }

    static func mcpText(_ data: Data) throws -> String {
        var object = ProviderParse.jsonObject(data)
        if object == nil {
            // Streamable HTTP may return an SSE envelope rather than a direct JSON response.
            for line in String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
                where line.hasPrefix("data:") {
                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if let candidate = ProviderParse.jsonObject(Data(payload.utf8)), candidate["result"] != nil {
                    object = candidate
                }
            }
        }
        guard let object, object["error"] == nil, let result = object["result"] as? [String: Any],
              result["isError"] as? Bool != true else { throw CustomGatewayError.toolFailed }
        guard let content = result["content"] as? [[String: Any]] else {
            throw CustomGatewayError.invalidResponse
        }
        let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        guard !text.isEmpty else { throw CustomGatewayError.invalidResponse }
        return text
    }

    static func netra(_ data: Data) throws -> [MetricLine] {
        let text = try mcpText(data)
        guard let object = ProviderParse.jsonObject(Data(text.utf8)),
              object["has_more"] as? Bool == false,
              let items = object["items"] as? [[String: Any]] else { throw CustomGatewayError.invalidResponse }
        var cost = 0.0, tokens = 0.0
        for item in items {
            guard item["currency"] as? String == "USD",
                  let nanos = ProviderParse.number(item["cost_nanos"]), nanos.isFinite, nanos >= 0,
                  let prompt = ProviderParse.number(item["prompt_tokens"]), prompt.isFinite, prompt >= 0,
                  let completion = ProviderParse.number(item["completion_tokens"]), completion.isFinite, completion >= 0 else {
                throw CustomGatewayError.invalidResponse
            }
            cost += nanos / 1_000_000_000
            tokens += prompt + completion
        }
        return [.values(label: "Last 24 Hours", values: [.init(number: cost, kind: .dollars),
                                                        .init(number: tokens, kind: .count, label: "tokens")])]
    }

    /// Netra's wallet is organization-wide and shared across API keys. The balance endpoint reports
    /// exact nano-USD strings; normalize the remaining credit into the app's dollar vocabulary.
    static func netraBalance(_ data: Data) throws -> [MetricLine] {
        let text = try mcpText(data)
        guard let object = ProviderParse.jsonObject(Data(text.utf8)),
              let balance = object["balance"] as? [String: Any],
              balance["currency"] as? String == "USD",
              let nanos = ProviderParse.number(balance["remaining_credit_nanos"]),
              nanos.isFinite, nanos >= 0 else { throw CustomGatewayError.invalidResponse }
        return [.values(label: "Balance", values: [.init(number: nanos / 1_000_000_000, kind: .dollars)])]
    }

    static func kenariBalance(_ data: Data) throws -> [MetricLine] {
        let text = try mcpText(data)
        guard let match = captures(#"Saldo:\s*Rp\s*([0-9.]+(?:,[0-9]+)?)"#, text),
              let value = rupiah(match[0]) else { throw CustomGatewayError.invalidResponse }
        return [.values(label: "Balance", values: [.init(number: value, kind: .count, label: "IDR")])]
    }

    static func kenariQuota(_ data: Data) throws -> (plan: String?, lines: [MetricLine]) {
        let text = try mcpText(data)
        let plan = captures(#"Paket (.+?) aktif\."#, text)?.first
        var lines: [MetricLine] = []
        for (window, label) in [("minggu", "Weekly"), ("30 hari", "30 Days")] {
            let pattern = "Jendela \(window): terpakai Rp ([0-9.]+(?:,[0-9]+)?), sisa Rp ([0-9.]+(?:,[0-9]+)?)"
            if let values = captures(pattern, text), let used = rupiah(values[0]), let left = rupiah(values[1]),
               used + left > 0 {
                lines.append(.progress(label: label, used: used, limit: used + left, format: .count(suffix: "IDR")))
            }
        }
        guard !lines.isEmpty else { throw CustomGatewayError.invalidResponse }
        return (plan, lines)
    }

    private static func rupiah(_ value: String) -> Double? {
        Double(value.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "."))
    }
    private static func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
