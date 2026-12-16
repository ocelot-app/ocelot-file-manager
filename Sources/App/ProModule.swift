import Foundation

/// Entry point of the closed Pro module (open core). The
/// module registers through the same seams plugins and built-ins use —
/// `CommandRegistry`, `ProExtensions` — and the core runs without it.
@MainActor
protocol ProModule {
  func install(into extensions: ProExtensions, registry: CommandRegistry)
}
