import Foundation

/// Shared pacing for long synchronous loops in the Engine.
public enum Cooperative {
  /// Check `Task.isCancelled` / `Task.checkCancellation()` this often: cheap
  /// enough to go unnoticed, frequent enough that Cancel feels immediate.
  public static let cancellationStride = 256
}
