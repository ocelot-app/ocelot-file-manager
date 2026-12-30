import Foundation

/// Permanent deletion asks first, and the answer may come minutes later.
/// Meanwhile another app may have put a different item at a path: an atomic
/// save, a sync client, a new download under the old name. What the
/// question showed is fingerprinted when it is asked, and only items still
/// the same entries are deleted. A local item edited in place is still
/// that item; one that is gone or replaced is not deleted.
public struct DeletionCheck: Sendable {
  /// Local items only: a server's items have no entry to fingerprint.
  private let fingerprints: [String: FSIdentity.Fingerprint]

  /// What may be deleted now, and what is no longer what the user saw.
  public struct Outcome: Sendable, Equatable {
    public var deletable: [URL] = []
    public var changed: [URL] = []
    /// Not there any more: deleted meanwhile, or its disk went away.
    public var gone: [URL] = []
  }

  /// One `lstat` per local item: call it off the main actor.
  public static func taking(_ urls: [URL]) -> DeletionCheck {
    var fingerprints: [String: FSIdentity.Fingerprint] = [:]
    for url in urls where url.isFileURL {
      fingerprints[url.path] = FSIdentity.Fingerprint.of(url)
    }
    return DeletionCheck(fingerprints: fingerprints)
  }

  /// A local item missing at the question (already gone then) is never
  /// deleted: what stands at its path now cannot be the one the user meant.
  public func sort(_ urls: [URL]) -> Outcome {
    var outcome = Outcome()
    for url in urls {
      guard url.isFileURL else {
        outcome.deletable.append(url)
        continue
      }
      if fingerprints[url.path]?.stillSameEntry(at: url) == true {
        outcome.deletable.append(url)
      } else if ItemAbsence.of(url) != nil {
        outcome.gone.append(url)
      } else {
        outcome.changed.append(url)
      }
    }
    return outcome
  }
}
