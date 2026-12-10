import Foundation

struct OpenAICostsDTO: Decodable {
    let data: [CostBucketDTO]
    let hasMore: Bool?
    let nextPage: String?

    enum CodingKeys: String, CodingKey {
        case data
        case hasMore = "has_more"
        case nextPage = "next_page"
    }
}

/// `{"error": {"message": …}}` — the refusal shape Anthropic and OpenAI share.
struct APIErrorEnvelopeDTO: Decodable {
    struct Detail: Decodable { let message: String? }
    let error: Detail?
}

struct AnthropicCostReportDTO: Decodable {
    let data: [AnthropicCostBucketDTO]
    let hasMore: Bool
    let nextPage: String?

    enum CodingKeys: String, CodingKey {
        case data
        case hasMore = "has_more"
        case nextPage = "next_page"
    }
}

struct AnthropicCostBucketDTO: Decodable {
    let results: [CostResultDTO]
}

struct CostBucketDTO: Decodable {
    let results: [CostResultDTO]

    enum CodingKeys: String, CodingKey { case results }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try? c.decode([CostResultDTO].self, forKey: .results)) ?? []
    }
}

struct CostResultDTO: Decodable {
    let amount: FlexibleAmountDTO?
    let currency: String?

    init(amount: FlexibleAmountDTO?, currency: String?) {
        self.amount = amount
        self.currency = currency
    }

    enum CodingKeys: String, CodingKey {
        case amount, cost, currency
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = (try? c.decode(FlexibleAmountDTO.self, forKey: .amount))
              ?? (try? c.decode(FlexibleAmountDTO.self, forKey: .cost))
        currency = c.flexibleString(.currency)
    }
}

struct FlexibleAmountDTO: Decodable {
    let value: Double?
    let currency: String?

    enum CodingKeys: String, CodingKey { case value, amount, total, currency }

    init(value: Double?, currency: String?) {
        self.value = value
        self.currency = currency
    }

    init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(Double.self) {
            self.value = value
            self.currency = nil
            return
        }
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            self.value = Double(value)
            self.currency = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = c.flexibleDouble(.value) ?? c.flexibleDouble(.amount) ?? c.flexibleDouble(.total)
        currency = c.flexibleString(.currency)
    }
}

enum CostAccumulator {
    static func total(from results: [CostResultDTO], emptyIsZero: Bool = false) -> (amount: Double, currency: String)? {
        if results.isEmpty, emptyIsZero { return (0, "usd") }
        var total = 0.0
        var currency: String?
        var sawAmount = false
        for result in results {
            guard let value = result.amount?.value else { continue }
            let resultCurrency = result.amount?.currency ?? result.currency ?? "usd"
            if let currency, currency != resultCurrency { return nil }
            currency = resultCurrency
            total += value
            sawAmount = true
        }
        guard sawAmount else { return nil }
        return (total, currency ?? "usd")
    }
}

private extension KeyedDecodingContainer {
    func flexibleDouble(_ key: Key) -> Double? {
        if let value = try? decode(Double.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return Double(value) }
        if let value = try? decode(String.self, forKey: key) { return Double(value) }
        return nil
    }

    func flexibleString(_ key: Key) -> String? {
        if let value = try? decode(String.self, forKey: key) { return value }
        return nil
    }
}
