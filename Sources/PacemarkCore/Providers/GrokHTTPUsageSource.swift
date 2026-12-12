import Darwin
import Foundation

struct GrokCredential: Sendable {
    let bearer: String
    let userID: String
}

struct GrokAuthFileReader: Sendable {
    let home: URL

    func readGrokCredential() throws(FailureReason) -> GrokCredential {
        let file = home.appendingPathComponent("auth.json")
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: throw .providerSetup(.grokAuthAbsent)
            case EACCES, EPERM: throw .providerSetup(.grokPermissionDenied)
            case ELOOP: throw .providerSetup(.grokUnsafePermissions)
            default: throw .providerSetup(.grokCredentialIO)
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .providerSetup(.grokCredentialIO) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw .providerSetup(.grokUnsafePermissions) }

        let maximumBytes = 262_144
        guard info.st_size <= maximumBytes else { throw .providerSetup(.grokMalformedAuth) }
        let data: Data?
        do { data = try handle.read(upToCount: maximumBytes + 1) }
        catch { throw .providerSetup(.grokCredentialIO) }
        guard let data, data.count <= maximumBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scope = root.keys.sorted().first(where: { $0.hasPrefix("https://auth.x.ai::") }),
              let entry = root[scope] as? [String: Any],
              (entry["auth_mode"] as? String)?.lowercased() != "web_login",
              let bearer = entry["key"] as? String, Self.isHeaderValue(bearer),
              let userID = entry["user_id"] as? String, Self.isHeaderValue(userID)
        else { throw .providerSetup(.grokMalformedAuth) }
        return GrokCredential(bearer: bearer, userID: userID)
    }

    private static func isHeaderValue(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}

struct GrokHTTPUsageSource: GrokUsageSource {
    private static let endpoint = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!
    private static let client = RedirectBlockingHTTPClient()

    private let reader: GrokAuthFileReader
    private let http: (any UsageFetching)?

    init(configuration: GrokACPUsageSource, http: (any UsageFetching)? = nil) {
        let home = configuration.environmentOverrides["GROK_HOME"].map {
            let workingDirectory = URL(fileURLWithPath: configuration.workingDirectory, isDirectory: true)
            return URL(fileURLWithPath: $0, isDirectory: true, relativeTo: workingDirectory)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok", isDirectory: true)
        reader = GrokAuthFileReader(home: home)
        self.http = http
    }

    func fetchUsage() async -> GrokUsageSourceResult {
        let read = await CLIProcessThread.run { Result(catching: reader.readGrokCredential) }
        let credential: GrokCredential
        switch read {
        case .success(let value): credential = value
        case .failure(let reason): return .failure(reason)
        }

        let headers = [
            "Authorization": "Bearer \(credential.bearer)",
            "X-XAI-Token-Auth": "xai-grok-cli",
            "x-userid": credential.userID,
        ]
        let retry = GrokUsageSourceResult.failure(.providerSetup(.grokTransientCapture))
        guard case .success(let result) = await (http ?? Self.client).get(url: Self.endpoint, headers: headers)
        else { return retry }
        switch result.status {
        case 200: return .payload(result.body, transport: .http)
        case 401, 403: return .failure(.providerSetup(.grokRejectedAuth))
        default: return retry
        }
    }
}
