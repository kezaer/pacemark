import Foundation

public enum AgentPaceToolError: LocalizedError, Equatable {
    case invalidArguments
    case unknownProvider

    public var errorDescription: String? {
        switch self {
        case .invalidArguments: "Pass a JSON object with an optional provider string."
        case .unknownProvider: "Unknown provider. Use claude, codex, grok, copilot, opencode or antigravity."
        }
    }
}

public enum AgentPaceTool {
    public static let name = "get_pace"
    public static let supportedProviders: Set<ProviderID> = [.claude, .codex, .grok, .copilot, .opencode, .antigravity]

    public static let description = """
        Read Pacemark’s cached quota pace when starting new work. Readings can be a few minutes old by design.
        Repeating the call in a poll loop never refreshes them. Pass provider to filter the accounts list.
        The pacemark object gives the app version and build.

        Each entry has a provider ID, an account label and a home. The grok ID includes the Agent CLI.
        Home is the client’s config directory, with ~ for the user’s home. A path containing @ gets an opaque
        identifier. An unresolved config directory reads as unavailable. Observed_at gives the oldest
        reading time among the limit blocks shown, in UTC.

        The main block shows an exhausted weekly or longer limit with a future reset first. Otherwise
        Pacemark shows the highest pace, an exhausted limit with unknown timing, or the longest limit
        in that order. For the Agent CLI usage panel,
        main shows the pool with the highest percentage used. Accounts without a long limit omit main.
        Period is weekly or monthly when known. Used_pct is the percentage used. Resets_in_hours is the
        rounded time left now, when the reset is known.

        Pace divides the observed usage speed by the remaining budget per day. A value of 1 is on pace.
        Above 1 is over pace. Below 1 is under pace. After a reset passes, only period remains. A window
        that just reset has room and omits pace during its first 10%. Pacemark also omits pace for unknown
        timing, rolling limits, unused pools and exhausted limits. Exhausted_until gives the future reset
        time in UTC when a limit is used up.

        The five_hour block appears when the short limit is exhausted or on track to run out before reset.
        Runs_out_in_min gives minutes from now, rounded up, with 0 if the estimated time has passed.
        Forecasts start once 10% of a scheduled window has elapsed. A rolling limit only reports exhaustion.

        The fable block appears when Claude reports a Fable limit and has the same fields as main.
        Fable work counts against both Claude’s main weekly limit and the Fable limit. The tighter limit
        determines the room left for Fable. Antigravity reports gemini and claude_gpt entries under pool.
        An unused pool shows a weekly period and 0 used. A missing pool shows unreadable with its pool name.

        T3_instances lists the T3 Code provider instance IDs signed in with this home, sorted. It is
        omitted when none match or T3 Code settings can't be read, and disabled instances never appear.

        Unreadable entries keep signed_out or unavailable and include detail with a code, message and known UTC
        timestamps for the last success and refresh attempt. Quote detail and the Pacemark version when reporting a problem.
        """

    public static let inputSchemaJSON = Data("""
        {
          "type": "object",
          "properties": {
            "provider": { "type": "string", "enum": ["claude", "codex", "grok", "copilot", "opencode", "antigravity"] }
          },
          "additionalProperties": false
        }
        """.utf8)

    public static let outputSchemaJSON = Data("""
        {
          "type": "object",
          "required": ["accounts", "pacemark"],
          "additionalProperties": false,
          "properties": {
            "pacemark": {
              "type": "object",
              "required": ["version", "build"],
              "additionalProperties": false,
              "properties": {
                "version": { "type": "string" },
                "build": { "type": "string" }
              }
            },
            "accounts": {
              "type": "array",
              "items": {
                "type": "object",
                "required": ["provider", "account", "home"],
                "additionalProperties": false,
                "dependentRequired": { "unreadable": ["detail"], "detail": ["unreadable"] },
                "properties": {
                  "provider": { "enum": ["claude", "codex", "grok", "copilot", "opencode", "antigravity"] },
                  "account": { "type": "string" },
                  "home": { "type": "string" },
                  "t3_instances": { "type": "array", "minItems": 1, "items": { "type": "string" } },
                  "observed_at": { "type": "string", "format": "date-time" },
                  "main": { "$ref": "#/$defs/longWindow" },
                  "fable": { "$ref": "#/$defs/longWindow" },
                  "five_hour": {
                    "type": "object",
                    "additionalProperties": false,
                    "oneOf": [{ "required": ["runs_out_in_min"] }, { "required": ["exhausted_until"] }],
                    "properties": {
                      "runs_out_in_min": { "type": "integer", "minimum": 0 },
                      "exhausted_until": { "type": "string", "format": "date-time" }
                    }
                  },
                  "pool": { "enum": ["gemini", "claude_gpt"] },
                  "unreadable": { "enum": ["signed_out", "unavailable"] },
                  "detail": {
                    "type": "object",
                    "required": ["code", "message"],
                    "additionalProperties": false,
                    "properties": {
                      "code": { "type": "string", "pattern": "^[a-z][a-z0-9_]*$" },
                      "message": { "type": "string" },
                      "last_success_at": { "type": "string", "format": "date-time" },
                      "last_attempt_at": { "type": "string", "format": "date-time" }
                    }
                  }
                }
              }
            }
          },
          "$defs": {
            "longWindow": {
              "type": "object",
              "minProperties": 1,
              "additionalProperties": false,
              "properties": {
                "period": { "enum": ["weekly", "monthly"] },
                "pace": { "type": "number", "minimum": 0 },
                "used_pct": { "type": "integer", "minimum": 0, "maximum": 100 },
                "resets_in_hours": { "type": "integer", "minimum": 0 },
                "exhausted_until": { "type": "string", "format": "date-time" }
              }
            }
          }
        }
        """.utf8)

    public static func provider(fromArguments data: Data) throws(AgentPaceToolError) -> ProviderID? {
        guard let arguments = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              arguments.keys.allSatisfy({ $0 == "provider" }) else { throw .invalidArguments }
        guard let value = arguments["provider"] else { return nil }
        guard let provider = value as? String else { throw .invalidArguments }
        let id = ProviderID(provider)
        guard supportedProviders.contains(id) else { throw .unknownProvider }
        return id
    }
}
