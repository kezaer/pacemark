import Foundation

public struct AgentPaceDetail: Encodable, Equatable, Sendable {
    public let code: String
    public let message: String
    public let lastSuccessAt: Date?
    public let lastAttemptAt: Date?

    private enum CodingKeys: String, CodingKey {
        case code, message
        case lastSuccessAt = "last_success_at"
        case lastAttemptAt = "last_attempt_at"
    }

    init(account: AgentPaceAccountInput, pool: AgentPool?) {
        let diagnosis = Self.diagnose(account, pool: pool)
        code = diagnosis.code
        message = diagnosis.message
        lastAttemptAt = account.lastAttemptAt

        lastSuccessAt = account.unreadableSource.lastSuccessByPool[pool]
    }

    // Diagnostics use authored text and fixed command names. Never interpolate FailureReason's payload.
    private typealias Diagnosis = (code: String, message: String)

    private static func diagnose(_ account: AgentPaceAccountInput, pool: AgentPool?) -> Diagnosis {
        let snapshot = account.snapshot
        if let pool {
            let name = pool == .gemini ? "Gemini" : "Claude and GPT"
            return ("pool_missing",
                    "Pacemark's cached Antigravity /usage report has no usable \(name) window. "
                    + "Use Check Now and report it to Pacemark if the pool is still missing, since this could be an upstream omission or a parsing issue.")
        }
        let failure = account.health.readingFailure
        if snapshot.providerID == .claude {
            switch account.capability {
            case .inconclusive(let issue):
                return claudeDiscoveryFailure(issue, previousFailure: failure)
            case .confirmedAbsent:
                let missing = diagnose(.claudeCLIMissing, provider: snapshot.providerID)
                return (missing.code, missing.message + claudeApprovalContext(after: failure))
            default:
                break
            }
        }
        if let failure {
            return diagnose(failure, provider: snapshot.providerID)
        }
        switch snapshot.freshness {
        case .pending:
            return ("no_reading_yet", "Pacemark has no cached reading yet. Use Check Now in Pacemark and wait for the first refresh.")
        case .live:
            if snapshot.planStatus == .noActivePlan {
                return ("opencode_no_active_plan",
                        "The OpenCode usage command found no Go plan for this Console workspace. "
                        + "This is a local account setup issue, so switch to a workspace with Go or activate a Go plan.")
            }
            return ("no_usable_reading",
                    "Pacemark's cached response has no usable quota windows. "
                    + "Use Check Now and report recurring missing windows to Pacemark as a possible provider or parsing issue.")
        case .stale(let failure):
            return diagnose(failure, provider: snapshot.providerID)
        }
    }

    private static func claudeDiscoveryFailure(
        _ issue: CLIExecutableDiscoveryIssue, previousFailure: FailureReason?
    ) -> Diagnosis {
        let cause = switch issue {
        case .shellTimeout: "The login shell timed out while Pacemark tried to locate the Claude Code CLI."
        case .shellSpawnFailure: "Pacemark could not start the login shell to locate the Claude Code CLI."
        case .invalidShellOutput: "Pacemark could not read the Claude Code CLI location from the login shell's response."
        case .inaccessibleCandidate: "Pacemark found a Claude Code CLI candidate it could not access."
        case .invalidatedHint: "Pacemark could not use its previously discovered Claude Code CLI location."
        case .launchRace: "Pacemark located the Claude Code CLI but could not launch it at that location."
        case .npmPrefixUnresolved: "Pacemark could not resolve the npm installation directory while looking for the Claude Code CLI."
        }
        return ("claude_cli_discovery_failed", cause
                + " Check that `claude --version` works in your login shell, then use Check Now and report recurring discovery failures to Pacemark."
                + claudeApprovalContext(after: previousFailure))
    }

    private static func claudeApprovalContext(after failure: FailureReason?) -> String {
        guard failure?.providerSetupOutcome == .claudeTrustRequired else { return "" }
        return " An earlier attempt stopped at workspace approval. The latest attempt could not reach that step."
    }

    private static func diagnose(_ failure: FailureReason, provider: ProviderID) -> Diagnosis {
        let source = usageSource(for: provider)
        switch failure {
        case .transient:
            return transientCapture(source: source)
        case .needsReauth:
            return ("reauth_required", "The account session was rejected when Pacemark checked \(source). "
                    + "This is a local sign-in issue, so open the affected account in Pacemark and choose Sign In Again.")
        case .scopeDenied:
            return ("scope_denied", "Pacemark's read of \(source) was denied permission to see usage. "
                    + "Check the account's usage access with the provider, then report the denial to Pacemark if usage works in the official client.")
        case .decode:
            return ("decode_failed", "Pacemark could not interpret the response from \(source). "
                    + "This may be a Pacemark parser issue or a provider format change, so update Pacemark and report it to Pacemark if it recurs.")
        case .notLoggedIn:
            return ("signed_out", "Pacemark has no signed-in session for \(source). "
                    + "This is a local setup issue, so choose Sign In for the affected account in Pacemark.")
        case .providerSetup(let outcome):
            return diagnose(outcome, provider: provider)
        }
    }

    private static func transientCapture(source: String) -> Diagnosis {
        ("transient_capture", "Pacemark could not finish reading \(source). "
         + "Use Check Now and report recurring failures to Pacemark as a possible client or provider issue.")
    }

    private static func usageSource(for provider: ProviderID) -> String {
        switch provider {
        case .claude: "the Claude Code /usage report"
        case .codex: "the Codex app-server usage response"
        case .grok: "Grok CLI billing or usage"
        case .cursor: "the Agent CLI usage command or legacy /usage panel"
        case .copilot: "the Copilot local server and session usage logs"
        case .opencode: "the OpenCode Go usage command"
        case .antigravity: "the Antigravity /usage report"
        default: "the official client's usage report"
        }
    }

    private static func diagnose(_ setup: ProviderSetupOutcome, provider: ProviderID) -> Diagnosis {
        let grokCommand = provider == .cursor ? "agent" : "grok"
        switch setup {
        case .claudeCLIMissing:
            return ("claude_cli_missing", "Pacemark could not find the Claude Code CLI in the login shell. "
                    + "This is a local setup issue, so install Claude Code or make `claude` available on the login shell's PATH.")
        case .claudeLoginRequired:
            return ("claude_login_required", "Claude Code requested sign-in before showing /usage. "
                    + "This is a local setup issue, so choose Sign In for the affected account in Pacemark.")
        case .claudeTrustRequired:
            return ("claude_trust_required", "Claude Code stopped at workspace approval before showing /usage. "
                    + "This is a local setup issue, so open Pacemark's Claude setup and approve the workspace in Claude Code.")
        case .claudeUnknownUI:
            return ("claude_unknown_ui", "Pacemark did not recognize the Claude Code screen it reached while requesting /usage. "
                    + "This could be a CLI UI change or a Pacemark parsing issue, so report it to Pacemark if Check Now repeats it.")
        case .claudeStartupQuestion:
            return ("claude_startup_question", "Claude Code paused on a one-time question before Pacemark could read /usage. "
                    + "This is a local setup issue, so open the affected account's setup in Pacemark and answer the question in Claude Code.")
        case .claudeTransientCapture, .grokTransientCapture, .cursorTransientCapture,
             .opencodeTransientCapture, .antigravityTransientCapture:
            return transientCapture(source: usageSource(for: provider))
        case .codexCLIMissing:
            return ("codex_cli_missing", "Pacemark could not find Codex to start its app-server. "
                    + "This is a local setup issue, so install the Codex CLI or make `codex` available on the login shell's PATH.")
        case .codexSignedOutInT3:
            return ("codex_signed_out_in_t3", "The Codex app-server found no subscription login in this T3 Code home. "
                    + "This is a local setup issue, so sign in to this T3 Code instance or use Sign In for its account in Pacemark.")
        case .codexSignedOutInFolder:
            return ("codex_signed_out_in_folder", "The Codex app-server found no subscription login in the tracked folder. "
                    + "This is a local setup issue, so choose Sign In for that folder in Pacemark.")
        case .codexAppServerUnsupported:
            return ("codex_app_server_unsupported", "The Codex app-server rejected the usage request as an unsupported method or parameters. "
                    + "Update the Codex CLI for this account and use Check Now. If Codex is already current, report this as a Pacemark bug and include the Codex CLI version.")
        case .codexAppServerResponseUnrecognized:
            return ("codex_app_server_response_unrecognized", "The Codex app-server replied, but Pacemark's decoder could not interpret the response. "
                    + "If Codex is already current, report this as a Pacemark bug and include the Codex CLI version. Otherwise update the CLI for this account and use Check Now.")
        case .codexAPIKeyHome:
            return ("codex_api_key_home", "The Codex app-server reported an API-key login, which has no subscription quota. "
                    + "This is a local account setup issue, so sign in with a ChatGPT subscription in the tracked Codex home.")
        case .codexHomeMissing:
            return ("codex_home_missing", "Pacemark could not find the tracked Codex home to read its usage. "
                    + "This is a local setup issue, so restore the folder or attach its current location in Pacemark.")
        case .codexAppServerUnavailable:
            return ("codex_app_server_unavailable", "Pacemark could not start or query the Codex app-server. "
                    + "Use Check Now and report recurring failures to Pacemark as a possible CLI or integration issue.")
        case .codexAuthAbsent:
            return ("codex_auth_absent", "Pacemark found no Codex subscription sign-in for this home. "
                    + "This is a local setup issue, so choose Sign In for that home in Pacemark to run `codex login`.")
        case .codexPermissionDenied:
            return ("codex_permission_denied", "macOS denied access to the Codex sign-in location during Pacemark's check. "
                    + "This is a local permissions issue, so check access to the tracked home and choose Sign In in Pacemark.")
        case .codexUnsafePermissions:
            return ("codex_unsafe_permissions", "Pacemark found that the Codex sign-in location was not private. "
                    + "This is a local permissions issue, so restore private access and choose Sign In Again in Pacemark.")
        case .codexMalformedAuth:
            return ("codex_malformed_auth", "Pacemark could not recognize the Codex sign-in record. "
                    + "Choose Sign In Again in Pacemark and report it to Pacemark if a fresh sign-in is still unreadable.")
        case .codexCredentialIO:
            return ("codex_credential_io", "Pacemark hit a local I/O error while checking Codex sign-in. "
                    + "Check that the tracked folder is accessible and use Check Now.")
        case .codexRejectedAuth:
            return ("codex_rejected_auth", "The Codex session was rejected during the sign-in check. "
                    + "This is a local sign-in issue, so choose Sign In Again for the account in Pacemark.")
        case .codexSessionUnverified:
            return ("codex_session_unverified", "Pacemark could not verify the Codex session through the app-server. "
                    + "Use Check Now and report repeated failures to Pacemark if the subscription works in the Codex CLI.")
        case .codexStorageMismatch:
            return ("codex_storage_mismatch", "Pacemark could not verify Codex sign-in in the storage configured for this home. "
                    + "This is a local setup issue, so start Sign In from the affected Pacemark account and complete it in Terminal.")
        case .codexCallbackIncomplete:
            return ("codex_callback_incomplete", "Pacemark checked for sign-in after the Codex handoff and the login was incomplete. "
                    + "This is a local setup issue, so start Sign In again and complete the official flow in Terminal.")
        case .grokCLIMissing:
            if provider == .cursor {
                return ("grok_cli_missing", "Pacemark could not launch the Agent CLI to read usage. "
                        + "This is a local setup issue, so reinstall the official Agent CLI or make `agent` available on the login shell's PATH.")
            }
            return ("grok_cli_missing", "Pacemark could not find the Grok Build CLI, which the Grok Bot desktop app does not provide. "
                    + "This is a local setup issue, so install the CLI with `curl -fsSL https://x.ai/cli/install.sh | bash`.")
        case .grokUpdateRequired:
            if provider == .cursor {
                return ("grok_update_required", "Pacemark checked `agent help usage` and this Agent CLI build lacks `agent usage --json`. "
                        + "This is a local CLI compatibility issue, so update the Agent CLI to a build that supports the command.")
            }
            return ("grok_update_required", "Pacemark tried `x.ai/billing` over ACP and checked `grok help usage`, "
                    + "finding that this CLI build supports neither billing nor `grok usage --json`. "
                    + "This is a local CLI compatibility issue, so run `grok update` for a build with `grok usage`, "
                    + "or run `grok update --channel unified` if the legacy CLI stays on its old channel.")
        case .grokAuthAbsent:
            return ("grok_auth_absent", "Pacemark checked \(grokCommand) and found no signed-in account. "
                    + "This is a local setup issue, so run `\(grokCommand) login` for the tracked home or choose Sign In in Pacemark.")
        case .grokPermissionDenied:
            return ("grok_permission_denied", "macOS denied access to the Grok sign-in location during Pacemark's check. "
                    + "This is a local permissions issue, so check access to the tracked home and choose Sign In in Pacemark.")
        case .grokUnsafePermissions:
            return ("grok_unsafe_permissions", "Pacemark found that the Grok sign-in location was not private. "
                    + "This is a local permissions issue, so restore private access and choose Sign In Again in Pacemark.")
        case .grokMalformedAuth:
            return ("grok_malformed_auth", "Pacemark could not recognize the Grok sign-in record. "
                    + "Run `\(grokCommand) login` for the tracked home and report recurring failures to Pacemark as a possible sign-in format change.")
        case .grokCredentialIO:
            return ("grok_credential_io", "Pacemark hit a local I/O error while checking Grok sign-in. "
                    + "Check that the tracked home is accessible and use Check Now.")
        case .grokRejectedAuth:
            return ("grok_rejected_auth", "Grok rejected the session during Pacemark's sign-in check. "
                    + "This is a local sign-in issue, so run `\(grokCommand) login` for the tracked home or choose Sign In Again in Pacemark.")
        case .cursorCLIMissing:
            return ("cursor_cli_missing", "Pacemark could not find the CLI for the legacy Agent /usage panel. "
                    + "This is a local setup issue, so install the Agent CLI and use Check Now.")
        case .cursorAuthAbsent:
            return ("cursor_auth_absent", "The legacy Agent CLI requested sign-in before showing /usage. "
                    + "This is a local setup issue, so sign in through the official Agent CLI and use Check Now.")
        case .cursorTrustRequired:
            return ("cursor_trust_required", "The legacy Agent CLI stopped at workspace approval before showing /usage. "
                    + "This is a local setup issue, so open the account's setup in Pacemark and approve the workspace.")
        case .cursorMCPApprovalRequired:
            return ("cursor_mcp_approval_required", "The legacy Agent CLI stopped for external-tool approval before showing /usage. "
                    + "This is a local setup issue, so review the configured tools in the Agent CLI and use Check Now.")
        case .cursorUnknownUI:
            return ("cursor_unknown_ui", "Pacemark did not recognize the legacy Agent CLI screen while requesting /usage. "
                    + "This could be a CLI UI change or a Pacemark parsing issue, so report it to Pacemark if Check Now repeats it.")
        case .copilotCLIMissing:
            return ("copilot_cli_missing", "Pacemark could not find the Copilot CLI to read its monthly allowance. "
                    + "This is a local setup issue, so install the GitHub Copilot CLI or make `copilot` available on the login shell's PATH.")
        case .copilotSignedOut:
            return ("copilot_signed_out", "The Copilot local server could not report an allowance because the CLI is signed out. "
                    + "This is a local setup issue, so sign in through the official Copilot CLI and use Check Now.")
        case .copilotLogsUnreadable:
            return ("copilot_logs_unreadable", "Pacemark could not read every Copilot session usage log needed for the monthly total. "
                    + "Check local read access to the logs and report it to Pacemark if accessible logs still fail.")
        case .opencodeCLIMissing:
            return ("opencode_cli_missing", "Pacemark could not find the OpenCode CLI to read Go usage. "
                    + "This is a local setup issue, so install OpenCode 2.2 or later or make `opencode` available on the login shell's PATH.")
        case .opencodeUpdateRequired:
            return ("opencode_update_required", "Pacemark checked the OpenCode version and requires 2.2 or later for the Go usage command. "
                    + "This is a local CLI compatibility issue, so review the OpenCode migration instructions before upgrading.")
        case .opencodeSignedOut:
            return ("opencode_signed_out", "The OpenCode usage command found no Console sign-in. "
                    + "This is a local setup issue, so choose Sign In for the OpenCode account in Pacemark.")
        case .opencodeConsoleSignInRequired:
            return ("opencode_console_sign_in_required", "The OpenCode usage command found an API-key connection with no Go quota. "
                    + "This is a local account setup issue, so sign in to OpenCode Console with the official CLI.")
        case .opencodeSignInExpired:
            return ("opencode_sign_in_expired", "The OpenCode usage command found that the Console session could not be refreshed. "
                    + "This is a local sign-in issue, so choose Sign In Again for the OpenCode account in Pacemark.")
        case .opencodeFormatChanged:
            return ("opencode_format_changed", "Pacemark could not parse the OpenCode Go usage response. "
                    + "This is likely a provider format or Pacemark parsing issue, so update Pacemark and report it there if it persists.")
        case .antigravityCLIMissing:
            return ("antigravity_cli_missing", "Pacemark could not find the Antigravity CLI to run /usage. "
                    + "This is a local setup issue, so install `agy` 1.5.9 or later for the selected source and use Check Now.")
        case .antigravityUpdateRequired:
            return ("antigravity_update_required", "Pacemark checked the Antigravity CLI version and requires `agy` 1.5.9 or later for /usage. "
                    + "This is a local CLI compatibility issue, so update the selected CLI and use Check Now.")
        case .antigravityUnsupportedClient:
            return ("antigravity_unsupported_client", "Pacemark paused Antigravity probes because it could not verify that the status command finished without a model turn. "
                    + "Update the selected Antigravity CLI (`agy`) and use Check Now. If it is already current, report the warning to Pacemark.")
        case .antigravitySignedOut:
            return ("antigravity_signed_out", "The Antigravity CLI prompted for sign-in instead of returning usage. "
                    + "This is a local sign-in issue, so choose Sign In for the selected Antigravity source in Pacemark.")
        case .antigravityT3SignInUnverified:
            return ("antigravity_t3_sign_in_unverified", "Pacemark could not verify sign-in through the selected T3 Code Antigravity source. "
                    + "Check the login in T3 Code, then use Check Now and report it to Pacemark if that login works in T3 Code.")
        case .antigravityManagedSourceUnavailable:
            return ("antigravity_managed_source_unavailable", "Pacemark could not find a usable Antigravity source in T3 Code. "
                    + "This is a local setup issue, so configure the source in T3 Code or select the system CLI in Pacemark.")
        case .antigravitySignInTargetUnknown:
            return ("antigravity_sign_in_target_unknown", "Pacemark could not tell which Antigravity source needs sign-in. "
                    + "Select a source and use Check Now, then report it to Pacemark if source detection still fails.")
        case .antigravityFormatChanged:
            return ("antigravity_format_changed", "Pacemark could not parse the Antigravity /usage response. "
                    + "This is likely a provider format or Pacemark parsing issue, so update Pacemark and report it there if it persists.")
        }
    }
}
