import Darwin
import Foundation

struct GrokCredential: Sendable {
    let bearer: String
    let userID: String
}

protocol GrokAuthReading: Sendable {
    func readGrokCredential() throws(GrokAuthReadError) -> GrokCredential
}

enum GrokAuthReadError: Error {
    case absent, permissionDenied, unsafePermissions, malformed, io
}

/// The legacy CLI billing read is the only subscription path that opens a CLI
/// sign-in file. Open the selected home's file once and check the descriptor
/// before reading. The bearer and user ID exist only for the billing request.
struct GrokAuthFileReader: GrokAuthReading {
    let home: URL

    func readGrokCredential() throws(GrokAuthReadError) -> GrokCredential {
        let file = home.appendingPathComponent("auth.json")
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: throw .absent
            case EACCES, EPERM: throw .permissionDenied
            case ELOOP: throw .unsafePermissions
            default: throw .io
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .io }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0 else { throw .unsafePermissions }

        let maximumBytes = 262_144
        guard info.st_size <= maximumBytes else { throw .malformed }
        let data: Data?
        do {
            data = try handle.read(upToCount: maximumBytes + 1)
        } catch { throw .io }
        guard let data, data.count <= maximumBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw .malformed }

        let entries = root.compactMap { scope, entry in
            scope.hasPrefix("https://auth.x.ai::") ? entry as? [String: Any] : nil
        }
        guard entries.count == 1, let entry = entries.first,
              (entry["auth_mode"] as? String)?.lowercased() != "web_login",
              let bearer = entry["key"] as? String, Self.isHeaderValue(bearer),
              let userID = entry["user_id"] as? String, Self.isHeaderValue(userID)
        else { throw .malformed }
        return GrokCredential(bearer: bearer, userID: userID)
    }

    private static func isHeaderValue(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}

struct GrokHTTPUsageSource: GrokUsageSource {
    private static let endpoint = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!
    private let authReader: any GrokAuthReading
    private let http: any UsageFetching
    private let officialUserID: String?

    init(
        authReader: any GrokAuthReading, officialUserID: String? = nil,
        http: any UsageFetching = RedirectBlockingHTTPClient()
    ) {
        self.authReader = authReader
        self.http = http
        self.officialUserID = officialUserID
    }

    func fetchUsage() async -> GrokUsageSourceResult {
        guard !Task.isCancelled else { return .methodUnavailable }
        let read = await CLIProcessThread.run { () -> Result<GrokCredential, GrokAuthReadError> in
            do throws(GrokAuthReadError) { return .success(try authReader.readGrokCredential()) }
            catch { return .failure(error) }
        }
        let credential: GrokCredential
        switch read {
        case .success(let value): credential = value
        case .failure(let error): return .failure(.providerSetup(error.setup))
        }

        // Stable clients without whoami have no official ID to compare. The
        // request still uses the credential from the selected CLI home only.
        if let officialUserID, credential.userID != officialUserID {
            return .failure(.providerSetup(.grokBillingAccountMismatch))
        }

        guard !Task.isCancelled else { return .methodUnavailable }
        let headers = [
            "Authorization": "Bearer \(credential.bearer)",
            "X-XAI-Token-Auth": "xai-grok-cli",
            "x-userid": credential.userID,
        ]
        switch await http.get(url: Self.endpoint, headers: headers) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let result):
            switch result.status {
            case 200: return .payload(result.body, transport: .http)
            case 401, 403: return .failure(.providerSetup(.grokRejectedAuth))
            case 429: return .failure(.transient("Rate limited, retrying"))
            default: return .failure(.transient("Grok billing service error (\(result.status))"))
            }
        }
    }
}

private extension GrokAuthReadError {
    var setup: ProviderSetupOutcome {
        switch self {
        case .absent: .grokAuthAbsent
        case .permissionDenied: .grokPermissionDenied
        case .unsafePermissions: .grokUnsafePermissions
        case .malformed: .grokMalformedAuth
        case .io: .grokCredentialIO
        }
    }
}
