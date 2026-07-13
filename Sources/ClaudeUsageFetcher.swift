import Foundation

/// Fetches and parses per-account Claude usage percentages from the
/// (unofficial, as of 2026-07) `GET /api/oauth/usage` endpoint.
///
/// Verified live 2026-07-12 (spec §10.1): the endpoint returns HTTP 200 with
/// `Authorization: Bearer <token>` + `anthropic-beta: oauth-2025-04-20` +
/// `anthropic-version: 2023-06-01`, and its `limits[]` array carries the
/// session/week/per-model percentages this type extracts. No degrade branch
/// is needed for the "endpoint unavailable" case described in the original
/// task brief — the spike cleared that gate.
enum ClaudeUsageFetcher {
    static var endpointURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    /// Outcome of a `fetch(token:completion:)` call. A plain `ClaudeAccountUsage?`
    /// can't distinguish "token is invalid" (HTTP 401 — the caller should mark
    /// the account invalid and notify) from any other failure (timeout, 5xx,
    /// unparseable body — transient, no action beyond "try again next poll").
    /// Design decision: this widens the brief's stated
    /// `(ClaudeAccountUsage?) -> Void` completion signature to carry that
    /// distinction, per the explicit glue requirement that 401 be
    /// distinguishable from other non-200 responses.
    enum FetchOutcome {
        case usage(ClaudeAccountUsage)
        case invalidToken
        case unavailable
    }

    // MARK: - Parsing (pure, unit-tested)

    /// Decodable mirror of the subset of the `/api/oauth/usage` response body
    /// this type reads. Only `limits[]` is consulted — the top-level
    /// `five_hour`/`seven_day` `utilization` fields are intentionally ignored
    /// because their 0-1-vs-0-100 scale convention is unverified; `percent`
    /// inside each `limits[]` entry is unambiguously 0-100.
    private struct UsageResponse: Decodable {
        let limits: [UsageLimitEntry]?
    }

    private struct UsageLimitEntry: Decodable {
        let kind: String
        let percent: Double?
        let scope: UsageLimitScope?
    }

    private struct UsageLimitScope: Decodable {
        let model: UsageLimitScopeModel?
    }

    private struct UsageLimitScopeModel: Decodable {
        let displayName: String?

        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
        }
    }

    /// Parses a `/api/oauth/usage` response body into `ClaudeAccountUsage`.
    ///
    /// Mapping (from `limits[]`, by `kind`):
    /// - `sessionPercent` <- the `"session"` entry's `percent`.
    /// - `weekPercent` <- the `"weekly_all"` entry's `percent`.
    /// - `perModelPercent[display_name]` <- each `"weekly_scoped"` entry's
    ///   `scope.model.display_name` -> `percent`.
    ///
    /// Returns `nil` only when `data` isn't a decodable usage response at all
    /// (malformed/unexpected JSON). A missing individual `kind` leaves the
    /// corresponding field `nil` (partial result). An empty or absent
    /// `limits[]` array is a valid "nothing known yet" result — not `nil`.
    static func parse(_ data: Data, now: Date) -> ClaudeAccountUsage? {
        guard let response = try? JSONDecoder().decode(UsageResponse.self, from: data) else {
            return nil
        }

        var sessionPercent: Double?
        var weekPercent: Double?
        var perModelPercent: [String: Double] = [:]

        for entry in response.limits ?? [] {
            switch entry.kind {
            case "session":
                sessionPercent = entry.percent
            case "weekly_all":
                weekPercent = entry.percent
            case "weekly_scoped":
                if let displayName = entry.scope?.model?.displayName, let percent = entry.percent {
                    perModelPercent[displayName] = percent
                }
            default:
                break
            }
        }

        return ClaudeAccountUsage(
            sessionPercent: sessionPercent,
            weekPercent: weekPercent,
            perModelPercent: perModelPercent,
            fetchedAt: now
        )
    }

    // MARK: - Network

    /// Fetches usage for `token`. Always calls `completion` exactly once,
    /// off-main (on the `URLSession` delegate queue). Callers that touch
    /// main-actor state (UI, notification store) must hop back to main.
    static func fetch(token: String, completion: @escaping (FetchOutcome) -> Void) {
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            guard error == nil, let httpResponse = response as? HTTPURLResponse else {
                completion(.unavailable)
                return
            }
            if httpResponse.statusCode == 401 {
                completion(.invalidToken)
                return
            }
            guard httpResponse.statusCode == 200, let data else {
                completion(.unavailable)
                return
            }
            guard let usage = parse(data, now: Date()) else {
                completion(.unavailable)
                return
            }
            completion(.usage(usage))
        }
        task.resume()
    }
}
