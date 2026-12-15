import Foundation

/// The startup-hang guard: restoring a saved path must never block launch.
/// `check` races a reachability probe against a timeout; a slow network share or
/// an unplugged disk simply loses the race and the caller falls back to Home.
public enum Reachability {
  public static func check(_ url: URL, timeout: TimeInterval = 2.0) async -> Bool {
    await check(url, timeout: timeout) { candidate in
      (try? candidate.checkResourceIsReachable()) == true && FSAccess.isReadableDirectory(candidate)
    }
  }

  /// Probe injected for tests. The probe (it may block) and its deadline run
  /// on GCD, never on the cooperative pool: a restored session probes every
  /// saved path at once, and as many hung shares as there are cores would
  /// otherwise pin every pool thread, so the deadline itself could not fire.
  /// A hung probe finishes later, unheard.
  public static func check(
    _ url: URL, timeout: TimeInterval,
    probe: @escaping @Sendable (URL) -> Bool
  ) async -> Bool {
    (try? await NetworkIO.run(timeout: .seconds(timeout), path: url.path) { probe(url) }) ?? false
  }
}
