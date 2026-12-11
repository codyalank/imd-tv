import Foundation

/// When a guide refresh imports a source, retries, or gives up (port of work/EpgRefreshWorker.kt's rules). The Apple TV
/// has no WorkManager: the app runs these itself (App/Guide.swift), on launch, on coming back on screen and hourly.
public enum GuideRefresh {
    /// A dead feed among good ones waits for the next period instead of re-importing every source.
    public static func shouldRetry(attempted: Int, failed: Int) -> Bool { attempted > 0 && failed == attempted }

    /// A restarted run skips a source imported since its `firstStart`; nil = this is its first attempt (or that isn't
    /// known). Only what that same run imported is skipped, so an interrupted refresh no longer ends with the old guide (#66).
    public static func importedThisRun(lastFetched: Int64?, firstStart: Int64?) -> Bool {
        guard let lastFetched, let firstStart else { return false }
        return lastFetched >= firstStart
    }

    /// Past its interval. The hour's grace leaves a guide that is just due to the periodic run (#84).
    public static func overdue(lastFetched: Int64?, now: Int64, intervalHours: Int) -> Bool {
        guard let lastFetched else { return true }
        return now - lastFetched > Int64(intervalHours + 1) * 3_600_000
    }

    /// About a quarter of an hour of tries; then the next return to the app (#84).
    public static func retryOverdue(failed: Int, attempt: Int) -> Bool { failed > 0 && attempt < 4 }

    /// The wait before try `attempt` + 1 of a failed run: 30 s doubling (WorkManager's exponential back-off), so four
    /// tries take about a quarter of an hour.
    public static func backoffSeconds(attempt: Int) -> Double { 30 * pow(2, Double(max(0, attempt))) }

    /// A source another run imported after this one was asked for (`queued`) isn't imported again, as long as the days
    /// kept are the same: the periodic run and Update now used to import the same guide twice (#76).
    public static func importedSince(lastFetched: Int64?, queued: Int64, sameDays: Bool) -> Bool {
        sameDays && (lastFetched ?? 0) >= queued
    }
}
