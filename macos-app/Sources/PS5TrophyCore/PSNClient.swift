import Foundation

public struct PSNHTTPResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
}

public protocol PSNHTTPTransport: Sendable {
    func perform(_ request: URLRequest) async throws -> PSNHTTPResponse
}

public final class SonyURLSessionTransport: NSObject, PSNHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private static let allowedHosts: Set<String> = [
        "ca.account.sony.com",
        "m.np.playstation.com",
        "us-prof.np.community.playstation.net",
    ]
    private static let maxResponseBytes = 4 * 1024 * 1024

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpAdditionalHeaders = ["Accept-Language": "en-US"]
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Never follow redirects automatically; OAuth authorize returns `?code=` in Location.
        completionHandler(nil)
    }

    public func perform(_ request: URLRequest) async throws -> PSNHTTPResponse {
        guard let url = request.url,
              url.scheme == "https",
              let host = url.host?.lowercased(),
              Self.allowedHosts.contains(host),
              url.user == nil,
              url.password == nil else {
            throw TrophySyncError.psnNetwork(.invalidHost)
        }
        let method = (request.httpMethod ?? "GET").uppercased()
        let allowedTokenPost = method == "POST"
            && host == "ca.account.sony.com"
            && url.path == "/api/authz/v3/oauth/token"
        guard method == "GET" || allowedTokenPost else {
            throw TrophySyncError.psnNetwork(.invalidMethod)
        }

        do {
            let (data, urlResponse) = try await session.data(for: request)
            guard let http = urlResponse as? HTTPURLResponse else {
                throw TrophySyncError.psnNetwork(.requestFailed)
            }
            guard data.count <= Self.maxResponseBytes else {
                throw TrophySyncError.psnNetwork(.responseTooLarge)
            }
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    headers[ks.lowercased()] = vs
                }
            }
            return PSNHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
        } catch let err as TrophySyncError {
            throw err
        } catch let err as CancellationError {
            throw err
        } catch let urlErr as URLError {
            if urlErr.code == .cancelled {
                throw TrophySyncError.psnNetwork(.cancelled)
            }
            if urlErr.code == .timedOut {
                throw TrophySyncError.psnNetwork(.timeout)
            }
            throw TrophySyncError.psnNetwork(.requestFailed)
        } catch {
            throw TrophySyncError.psnNetwork(.requestFailed)
        }
    }
}

public struct PSNBulkDownloadProgress: Equatable, Sendable {
    public let phase: String
    public let completedTitles: Int
    public let totalTitles: Int
    public let currentTitleName: String

    public init(phase: String, completedTitles: Int, totalTitles: Int, currentTitleName: String) {
        self.phase = phase
        self.completedTitles = completedTitles
        self.totalTitles = totalTitles
        self.currentTitleName = currentTitleName
    }
}

public actor PSNClient {
    private static let authBase = "https://ca.account.sony.com/api/authz/v3/oauth"
    private static let trophyBase = "https://m.np.playstation.com/api/trophy"
    private static let legacyProfileBase = "https://us-prof.np.community.playstation.net/userProfile/v1/users"
    private static let oauthClientID = "09515159-7237-4370-9b40-3806e67c0891"
    private static let oauthRedirectURI = "com.scee.psxandroid.scecompcall://redirect"
    private static let oauthScope = "psn:mobile.v2.core psn:clientapp"
    private static let oauthBasicAuth = "Basic MDk1MTUxNTktNzIzNy00MzcwLTliNDAtMzgwNmU2N2MwODkxOnVjUGprYTV0bnRCMktxc1A="

    private struct TokenState {
        let accessToken: String
        let refreshToken: String
        let expiresAt: Date
    }

    private struct OAuthTokenResponse: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: Int
    }

    private struct TrophySummaryResponse: Decodable {
        let accountId: String
        let trophyLevel: Int?
        let earnedTrophies: PSNEarnedCounts?
    }

    private static let profileBase = "https://m.np.playstation.com/api/userProfile/v1/internal/users"

    private struct LegacyProfileResponse: Decodable {
        struct ProfileObj: Decodable {
            let onlineId: String?
            let accountId: String?
        }
        let profile: ProfileObj?
        let onlineId: String?
        let accountId: String?
    }

    private struct UserTitlesPage: Decodable {
        struct Item: Decodable {
            let npCommunicationId: String
            let npServiceName: String?
            let trophyTitleName: String?
            let trophyTitlePlatform: String?
            let progress: Int?
            let trophySetVersion: String?
            let trophyTitleIconUrl: String?
            let earnedTrophies: PSNEarnedCounts?
        }
        let trophyTitles: [Item]?
        let totalItemCount: Int?
        let nextOffset: Int?
    }

    private protocol TrophyPageResponse: Decodable {
        associatedtype TrophyItem
        var trophySetVersion: String? { get }
        var totalItemCount: Int? { get }
        var nextOffset: Int? { get }
        var trophies: [TrophyItem]? { get }
    }

    private struct TitleMetadataPage: TrophyPageResponse {
        let trophySetVersion: String?
        let totalItemCount: Int?
        let nextOffset: Int?
        let trophies: [PSNAPIMetadataTrophy]?
    }

    private struct TitleEarnedPage: TrophyPageResponse {
        let trophySetVersion: String?
        let totalItemCount: Int?
        let nextOffset: Int?
        let trophies: [PSNAPIEarnedTrophy]?
    }

    private let transport: PSNHTTPTransport
    private let sessionStore: SessionTokenStore?
    private let now: @Sendable () -> Date

    private var tokens: TokenState?
    private var profile: PSNProfileSummary?
    private var titles: [PSNTitleSummary] = []
    private var sessionRemembered = false
    private var sessionWarning: PSNErrorCode?

    public init(
        transport: PSNHTTPTransport = SonyURLSessionTransport(),
        sessionStore: SessionTokenStore? = KeychainSessionStore(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.sessionStore = sessionStore
        self.now = now
    }

    public static let sonySignInURL = URL(string: "https://www.playstation.com/")!
    public static let sonyNpssoURL = URL(string: "https://ca.account.sony.com/api/v1/ssocookie")!

    public func currentState() -> (
        connected: Bool,
        sessionRemembered: Bool,
        sessionWarning: PSNErrorCode?,
        profile: PSNProfileSummary?,
        titles: [PSNTitleSummary]
    ) {
        (tokens != nil, sessionRemembered, sessionWarning, profile, titles)
    }

    public func restoreSavedSession() async throws -> PSNProfileSummary? {
        guard let savedToken = try await sessionStore?.loadRefreshToken() else {
            return nil
        }
        do {
            let renewed = try await exchangeRefreshToken(savedToken)
            tokens = renewed
            await persistRefreshToken(renewed.refreshToken)
            let loadedProfile = try await fetchProfile()
            profile = loadedProfile
            return loadedProfile
        } catch let err as TrophySyncError {
            if case .psnNetwork(let code) = err, code == .sessionExpired || code == .authFailed {
                try? await disconnect(forgetSession: true)
            }
            throw err
        }
    }

    public func connect(npssoInput: String) async throws -> PSNProfileSummary {
        let trimmed = npssoInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var rawNpsso = trimmed
        if trimmed.hasPrefix("{") {
            guard let data = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let extracted = json["npsso"] as? String else {
                throw TrophySyncError.psnNetwork(.invalidNpsso)
            }
            rawNpsso = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard rawNpsso.range(of: #"^[A-Za-z0-9_+/=-]{64}$"#, options: .regularExpression) != nil else {
            throw TrophySyncError.psnNetwork(.invalidNpsso)
        }

        tokens = nil
        profile = nil
        titles = []
        sessionRemembered = false
        sessionWarning = nil

        let code = try await exchangeNpssoForCode(rawNpsso)
        let newTokens = try await exchangeCodeForTokens(code)
        tokens = newTokens
        let loadedProfile = try await fetchProfile()
        profile = loadedProfile
        await persistRefreshToken(newTokens.refreshToken)
        return loadedProfile
    }

    public func disconnect(forgetSession: Bool = true) async throws {
        tokens = nil
        profile = nil
        titles = []
        sessionRemembered = false
        sessionWarning = nil
        if forgetSession {
            try await sessionStore?.clear()
        }
    }

    private struct UserProfileResponse: Decodable {
        struct ProfileBody: Decodable { let onlineId: String? }
        let profile: ProfileBody?
        let onlineId: String?
    }

    public func resolveOnlineID(_ onlineID: String) async throws -> PSNAccountInfo {
        let trimmed = onlineID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              var comps = URLComponents(string: "\(Self.legacyProfileBase)/\(escaped)/profile2") else {
            throw TrophySyncError.psnNetwork(.notFound)
        }
        comps.queryItems = [URLQueryItem(name: "fields", value: "npId,onlineId,accountId")]
        let res: LegacyProfileResponse = try await authorizedGET(comps.url!)
        let aid = res.profile?.accountId ?? res.accountId ?? ""
        let oid = res.profile?.onlineId ?? res.onlineId ?? trimmed
        guard !aid.isEmpty else {
            throw TrophySyncError.psnNetwork(.notFound)
        }
        let hex = try TrophyIdentifiers.accountHex(fromDecimalAccountID: aid)
        return PSNAccountInfo(accountId: aid, accountHex: hex, onlineId: String(oid.prefix(64)))
    }

    public func listTitles(accountID: String = "me") async throws -> [PSNTitleSummary] {
        guard profile != nil else {
            throw TrophySyncError.psnNetwork(.notConnected)
        }
        let userKey = accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "me" : accountID
        var collected: [PSNTitleSummary] = []
        var seen = Set<String>()
        var offset = 0
        var expected: Int?

        for _ in 0..<100 {
            try Task.checkCancellation()
            var comps = URLComponents(string: "\(Self.trophyBase)/v1/users/\(userKey)/trophyTitles")!
            comps.queryItems = [
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "offset", value: String(offset)),
            ]
            let page: UserTitlesPage = try await authorizedGET(comps.url!)
            guard let items = page.trophyTitles else {
                throw TrophySyncError.psnNetwork(.invalidResponse)
            }
            if let total = page.totalItemCount {
                guard total >= 0, total <= 10_000 else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                if let exp = expected, exp != total {
                    throw TrophySyncError.psnNetwork(.changedDuringDownload)
                }
                expected = total
            }
            for item in items {
                guard TrophyIdentifiers.isValidNPWR(item.npCommunicationId) else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                let service = item.npServiceName ?? (item.trophyTitlePlatform == "PS5" ? "trophy2" : "trophy")
                guard service == "trophy" || service == "trophy2" else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                let key = "\(service):\(item.npCommunicationId)"
                guard !seen.contains(key) else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                seen.insert(key)
                collected.append(PSNTitleSummary(
                    key: key,
                    npCommunicationId: item.npCommunicationId,
                    npServiceName: service,
                    name: String((item.trophyTitleName ?? item.npCommunicationId).prefix(1000)),
                    platform: item.trophyTitlePlatform ?? "",
                    progress: item.progress ?? 0,
                    trophySetVersion: item.trophySetVersion ?? "01.00",
                    earnedTrophies: item.earnedTrophies ?? PSNEarnedCounts(),
                    iconUrl: item.trophyTitleIconUrl
                ))
            }
            if let next = page.nextOffset {
                guard next > offset, !items.isEmpty else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                offset = next
                continue
            }
            if expected == nil || collected.count >= expected! {
                if let exp = expected, collected.count != exp {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                titles = collected
                return collected
            }
            guard !items.isEmpty else {
                throw TrophySyncError.psnNetwork(.invalidResponse)
            }
            offset += items.count
        }
        throw TrophySyncError.psnNetwork(.tooManyResults)
    }

    public func downloadTitleSnapshot(
        _ title: PSNTitleSummary,
        accountID: String = "me",
        accountOverride: PSNAccountInfo? = nil
    ) async throws -> PSNTitleSnapshot {
        guard let currentProfile = profile else {
            throw TrophySyncError.psnNetwork(.notConnected)
        }
        let (metaVersion, metaTrophies) = try await fetchMetadataTrophies(for: title)
        let (earnedVersion, earnedTrophies) = try await fetchEarnedTrophies(for: title, accountID: accountID)
        return try PSNBackupCodec.buildSnapshot(
            account: accountOverride ?? currentProfile.account,
            title: title,
            metaSetVersion: metaVersion,
            metadataTrophies: metaTrophies,
            earnedSetVersion: earnedVersion,
            earnedTrophies: earnedTrophies,
            downloadedAt: TrophyTimestamp.formatISO(now(), includeMillis: true)
        )
    }

    public func downloadAllTitles(
        ps5Only: Bool = false,
        targetOnlineID: String? = nil,
        onProgress: (@Sendable (PSNBulkDownloadProgress) -> Void)? = nil
    ) async throws -> PSNLoadedLibrary {
        guard let currentProfile = profile else {
            throw TrophySyncError.psnNetwork(.notConnected)
        }
        let trimmedTarget = targetOnlineID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var userKey = "me"
        var exportAccount = currentProfile.account
        if !trimmedTarget.isEmpty && trimmedTarget.lowercased() != "me" {
            onProgress?(PSNBulkDownloadProgress(phase: "Looking up \(trimmedTarget)…", completedTitles: 0, totalTitles: 0, currentTitleName: ""))
            let targetAcct = try await resolveOnlineID(trimmedTarget)
            userKey = targetAcct.accountId
            exportAccount = targetAcct
        }

        onProgress?(PSNBulkDownloadProgress(phase: "Fetching PSN game library…", completedTitles: 0, totalTitles: 0, currentTitleName: ""))
        let allTitles = try await listTitles(accountID: userKey)

        var targetTitles: [PSNTitleSummary] = []
        var skipped: [PSNSkippedTitleNotice] = []
        for t in allTitles {
            if ps5Only && !t.isPS5 {
                skipped.append(PSNSkippedTitleNotice(
                    npCommunicationId: t.npCommunicationId,
                    npServiceName: t.npServiceName,
                    name: t.name,
                    platform: t.platform,
                    reason: "Non-PS5 trophy set (\(t.platform)) cannot be merged into PS5 TRPTITLE.DAT"
                ))
            } else {
                targetTitles.append(t)
            }
        }

        var snapshots: [PSNTitleSnapshot] = []
        snapshots.reserveCapacity(targetTitles.count)
        for (idx, title) in targetTitles.enumerated() {
            try Task.checkCancellation()
            onProgress?(PSNBulkDownloadProgress(
                phase: "Downloading trophies",
                completedTitles: idx,
                totalTitles: targetTitles.count,
                currentTitleName: title.name
            ))
            let snap = try await downloadTitleSnapshot(title, accountID: userKey, accountOverride: exportAccount)
            snapshots.append(snap)
            onProgress?(PSNBulkDownloadProgress(
                phase: "Downloading trophies",
                completedTitles: idx + 1,
                totalTitles: targetTitles.count,
                currentTitleName: title.name
            ))
        }

        return PSNLoadedLibrary(
            source: .authenticatedSession,
            exportedAt: TrophyTimestamp.formatISO(now(), includeMillis: true),
            account: exportAccount,
            snapshots: snapshots,
            skippedTitles: skipped
        )
    }

    // MARK: - Private OAuth & Paging

    private func persistRefreshToken(_ token: String) async {
        guard let store = sessionStore else { return }
        do {
            try await store.saveRefreshToken(token)
            sessionRemembered = true
            sessionWarning = nil
        } catch let err as TrophySyncError {
            sessionRemembered = false
            if case .psnNetwork(let code) = err {
                sessionWarning = code
            } else {
                sessionWarning = .keychainSaveFailed
            }
        } catch {
            sessionRemembered = false
            sessionWarning = .keychainSaveFailed
        }
    }

    private func exchangeNpssoForCode(_ npsso: String) async throws -> String {
        var comps = URLComponents(string: "\(Self.authBase)/authorize")!
        comps.queryItems = [
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "client_id", value: Self.oauthClientID),
            URLQueryItem(name: "redirect_uri", value: Self.oauthRedirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.oauthScope),
        ]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "GET"
        req.setValue("npsso=\(npsso)", forHTTPHeaderField: "Cookie")

        let response = try await transport.perform(req)
        guard (300..<400).contains(response.statusCode),
              let location = response.headers["location"],
              let queryPart = location.split(separator: "?", maxSplits: 1).dropFirst().first,
              let code = URLComponents(string: "https://localhost?\(queryPart)")?.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            throw TrophySyncError.psnNetwork(.authFailed)
        }
        return code
    }

    private func exchangeCodeForTokens(_ code: String) async throws -> TokenState {
        try await postTokenForm([
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: Self.oauthRedirectURI),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "token_format", value: "jwt"),
        ])
    }

    private func exchangeRefreshToken(_ refreshToken: String) async throws -> TokenState {
        try await postTokenForm([
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "token_format", value: "jwt"),
            URLQueryItem(name: "scope", value: Self.oauthScope),
        ])
    }

    private func postTokenForm(_ items: [URLQueryItem]) async throws -> TokenState {
        var comps = URLComponents()
        comps.queryItems = items
        var req = URLRequest(url: URL(string: "\(Self.authBase)/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.oauthBasicAuth, forHTTPHeaderField: "Authorization")
        req.httpBody = (comps.percentEncodedQuery ?? "").data(using: .utf8)

        let res = try await transport.perform(req)
        if res.statusCode == 400 {
            throw TrophySyncError.psnNetwork(.authFailed)
        }
        try checkHTTPStatus(res.statusCode)
        let parsed = try JSONDecoder().decode(OAuthTokenResponse.self, from: res.body)
        guard parsed.access_token.count >= 8, !parsed.refresh_token.isEmpty, parsed.expires_in > 0 else {
            throw TrophySyncError.psnNetwork(.authFailed)
        }
        return TokenState(
            accessToken: parsed.access_token,
            refreshToken: parsed.refresh_token,
            expiresAt: now().addingTimeInterval(TimeInterval(parsed.expires_in))
        )
    }

    private func currentAccessToken() async throws -> String {
        guard let current = tokens else {
            throw TrophySyncError.psnNetwork(.notConnected)
        }
        if current.expiresAt < now().addingTimeInterval(60) {
            let renewed = try await exchangeRefreshToken(current.refreshToken)
            tokens = renewed
            await persistRefreshToken(renewed.refreshToken)
            return renewed.accessToken
        }
        return current.accessToken
    }

    private func fetchProfile() async throws -> PSNProfileSummary {
        let summaryURL = URL(string: "\(Self.trophyBase)/v1/users/me/trophySummary")!
        let summary: TrophySummaryResponse = try await authorizedGET(summaryURL)
        let hex = try TrophyIdentifiers.accountHex(fromDecimalAccountID: summary.accountId)

        var onlineId = ""
        if let profileURL = URL(string: "\(Self.profileBase)/\(summary.accountId)/profiles") {
            do {
                let userProf: UserProfileResponse = try await authorizedGET(profileURL)
                onlineId = userProf.profile?.onlineId ?? userProf.onlineId ?? ""
            } catch let err as TrophySyncError {
                if case .psnNetwork(let code) = err,
                   code == .cancelled || code == .timeout || code == .sessionExpired {
                    throw err
                }
            }
        }
        return PSNProfileSummary(
            account: PSNAccountInfo(
                accountId: summary.accountId,
                accountHex: hex,
                onlineId: String(onlineId.prefix(64))
            ),
            level: summary.trophyLevel,
            earnedTrophies: summary.earnedTrophies ?? PSNEarnedCounts()
        )
    }

    private func fetchMetadataTrophies(for title: PSNTitleSummary) async throws -> (String, [PSNAPIMetadataTrophy]) {
        try await paginateTrophyPages(
            path: "/v1/npCommunicationIds/\(title.npCommunicationId)/trophyGroups/all/trophies",
            title: title,
            pageType: TitleMetadataPage.self,
            idOf: \.trophyId
        )
    }

    private func fetchEarnedTrophies(for title: PSNTitleSummary, accountID: String = "me") async throws -> (String, [PSNAPIEarnedTrophy]) {
        let userKey = accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "me" : accountID
        return try await paginateTrophyPages(
            path: "/v1/users/\(userKey)/npCommunicationIds/\(title.npCommunicationId)/trophyGroups/all/trophies",
            title: title,
            pageType: TitleEarnedPage.self,
            idOf: \.trophyId
        )
    }

    private func paginateTrophyPages<Page: TrophyPageResponse>(
        path: String,
        title: PSNTitleSummary,
        pageType: Page.Type,
        idOf: (Page.TrophyItem) -> Int
    ) async throws -> (String, [Page.TrophyItem]) {
        var all: [Page.TrophyItem] = []
        var seen = Set<Int>()
        var offset = 0
        var expected: Int?
        var setVersion: String?

        for _ in 0..<100 {
            try Task.checkCancellation()
            var comps = URLComponents(string: "\(Self.trophyBase)\(path)")!
            comps.queryItems = [
                URLQueryItem(name: "npServiceName", value: title.npServiceName),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "offset", value: String(offset)),
            ]
            let page: Page = try await authorizedGET(comps.url!)
            guard let items = page.trophies else {
                throw TrophySyncError.psnNetwork(.invalidResponse)
            }
            if let v = page.trophySetVersion {
                if let prev = setVersion, prev != v {
                    throw TrophySyncError.psnNetwork(.changedDuringDownload)
                }
                setVersion = v
            }
            if let total = page.totalItemCount {
                guard total >= 0, total <= 10_000 else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                if let exp = expected, exp != total {
                    throw TrophySyncError.psnNetwork(.changedDuringDownload)
                }
                expected = total
            }
            for item in items {
                let tid = idOf(item)
                guard !seen.contains(tid) else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                seen.insert(tid)
                all.append(item)
            }
            if let next = page.nextOffset {
                guard next > offset, !items.isEmpty else {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                offset = next
                continue
            }
            if expected == nil || all.count >= expected! {
                if let exp = expected, all.count != exp {
                    throw TrophySyncError.psnNetwork(.invalidResponse)
                }
                return (setVersion ?? title.trophySetVersion, all)
            }
            guard !items.isEmpty else {
                throw TrophySyncError.psnNetwork(.invalidResponse)
            }
            offset += items.count
        }
        throw TrophySyncError.psnNetwork(.tooManyResults)
    }

    private func authorizedGET<T: Decodable>(_ url: URL) async throws -> T {
        let token = try await currentAccessToken()
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("en-US", forHTTPHeaderField: "Accept-Language")
        let res = try await transport.perform(req)
        try checkHTTPStatus(res.statusCode)
        do {
            return try JSONDecoder().decode(T.self, from: res.body)
        } catch {
            throw TrophySyncError.psnNetwork(.invalidResponse)
        }
    }

    private func checkHTTPStatus(_ status: Int) throws {
        guard status >= 400 else { return }
        switch status {
        case 401: throw TrophySyncError.psnNetwork(.sessionExpired)
        case 403: throw TrophySyncError.psnNetwork(.privacyDenied)
        case 404: throw TrophySyncError.psnNetwork(.notFound)
        case 429: throw TrophySyncError.psnNetwork(.rateLimited)
        default: throw TrophySyncError.psnNetwork(.requestFailed)
        }
    }
}
