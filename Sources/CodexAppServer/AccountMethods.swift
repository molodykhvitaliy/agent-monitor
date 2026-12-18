import Foundation

/// The three account calls, with their method names and parameter shapes in one
/// place.
///
/// Each was checked against the binary on 2026-08-19, and the parameter column
/// is not a detail: `account/read` is **rejected** without `params`
/// (`-32600 missing field params`). The quota read omits params, which works
/// with the historical null-only shape and newer optional client capabilities.
///
/// `account/usage/read` took none either until `0.148.0`, which gave it an
/// *optional* `params` carrying a `threadId`. Omitting it is still correct and
/// is what `.omitted` sends. AgentBar does not send a `threadId`: asking for one
/// thread's spend is how the reply comes to carry `threadUsage`, which the
/// generated models deliberately decline. See docs/dev/platform-integration.md
/// §3.2.
public enum AccountMethods {
    /// Subscription limits. The one call the refresh cycle makes.
    public static let rateLimits = "account/rateLimits/read"
    /// Account metadata. The quota observation path does not ask for it.
    public static let account = "account/read"
    /// Lifetime token counters. Implemented, tested, and **not called by the
    /// refresh cycle**: it reports what an account has spent rather than what it
    /// has left, the design has no surface for it, and AgentBar does not make a
    /// request whose answer nothing reads.
    public static let usage = "account/usage/read"

    public static func readRateLimits(
        on exchange: AppServerExchange
    ) async throws -> GetAccountRateLimitsResponse {
        try await exchange.call(
            method: rateLimits, params: .omitted, returning: GetAccountRateLimitsResponse.self)
    }

    /// Reads the signed-in account.
    ///
    /// The parameter object is deliberately empty. The schema offers one flag
    /// there, which asks Codex to renew a credential before answering, and
    /// AgentBar does not ask a provider's own tooling to touch a credential on
    /// its behalf — see docs/dev/tos-boundary.md. `JSONRPC.Parameters` cannot
    /// express it, so this is a property of the types rather than a habit.
    public static func readAccount(
        on exchange: AppServerExchange
    ) async throws -> GetAccountResponse {
        try await exchange.call(
            method: account, params: .empty, returning: GetAccountResponse.self)
    }

    public static func readTokenUsage(
        on exchange: AppServerExchange
    ) async throws -> GetAccountTokenUsageResponse {
        try await exchange.call(
            method: usage, params: .omitted, returning: GetAccountTokenUsageResponse.self)
    }
}
