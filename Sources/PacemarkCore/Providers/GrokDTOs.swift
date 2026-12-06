import Foundation

struct GrokCLIAuthStatusDTO: Decodable {
    let status: String
    let isAuthenticated: Bool
    let email: String?
    let userID: String?

    private enum CodingKeys: String, CodingKey { case status, isAuthenticated, userInfo, email, userId }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        status = try fields.decode(String.self, forKey: .status)
        isAuthenticated = try fields.decode(Bool.self, forKey: .isAuthenticated)
        let userInfo = try? fields.nestedContainer(keyedBy: CodingKeys.self, forKey: .userInfo)
        email = (try? userInfo?.decode(String.self, forKey: .email)) ?? (try? fields.decode(String.self, forKey: .email))
        userID = userInfo.flatMap(Self.decodeUserID) ?? Self.decodeUserID(fields)
    }

    private static func decodeUserID(_ fields: KeyedDecodingContainer<CodingKeys>) -> String? {
        if let id = try? fields.decode(String.self, forKey: .userId) { return id }
        // Current clients use JSON integers. Decode directly to preserve precision.
        return (try? fields.decode(UInt64.self, forKey: .userId)).map(String.init)
    }
}

struct GrokCLIUsageReportDTO: Decodable {
    let status: String
    let plan: String?
    let period: String?
    let usedPercent: Double?
    let resetsAt: String?
}

/// Wire shape returned by the Grok Build billing surface. The endpoint has shipped
/// both percentage/period fields and older cent-based fields, so decoding stays
/// additive and the provider decides which representation is authoritative.
struct GrokBillingResponseDTO: Decodable {
    let config: GrokBillingConfigDTO?
    let subscriptionTier: String?
}

struct GrokBillingConfigDTO: Decodable {
    let creditUsagePercent: Double?
    let currentPeriod: GrokUsagePeriodDTO?
    let monthlyLimit: GrokCentDTO?
    let used: GrokCentDTO?
    let onDemandCap: GrokCentDTO?
    let onDemandUsed: GrokCentDTO?
    let prepaidBalance: GrokCentDTO?
    let isUnifiedBillingUser: Bool?
    let billingPeriodStart: String?
    let billingPeriodEnd: String?
}

struct GrokUsagePeriodDTO: Decodable {
    let type: String?
    let start: String?
    let end: String?
}

struct GrokCentDTO: Decodable {
    let val: Double

    private enum CodingKeys: String, CodingKey { case val }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(Double.self, forKey: .val) {
            val = value
        } else if let value = try? container.decode(Int.self, forKey: .val) {
            val = Double(value)
        } else if let value = try? container.decode(String.self, forKey: .val),
                  let parsed = Double(value) {
            val = parsed
        } else if !container.contains(.val) {
            // proto3 JSON omits zero-valued scalars, so a zero Cent is `{}`.
            val = 0
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .val,
                in: container,
                debugDescription: "Unsupported cent value"
            )
        }
    }
}

enum GrokPeriodType {
    static func kind(_ raw: String?, duration: TimeInterval? = nil) -> WindowKind {
        let label = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch label?.uppercased() {
        case "USAGE_PERIOD_TYPE_WEEKLY", "WEEKLY", "WEEK":
            return BillingPeriodWindowClassifier.kind(periodType: "weekly", durationSeconds: duration)
        case "USAGE_PERIOD_TYPE_MONTHLY", "MONTHLY", "MONTH":
            return BillingPeriodWindowClassifier.kind(periodType: "monthly", durationSeconds: duration)
        case "USAGE_PERIOD_TYPE_UNSPECIFIED":
            return .unspecifiedBillingPeriod
        default:
            return BillingPeriodWindowClassifier.kind(periodType: label, durationSeconds: nil)
        }
    }
}
