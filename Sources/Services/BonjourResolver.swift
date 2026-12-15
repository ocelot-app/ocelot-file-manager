import Foundation
import dnssd

/// Resolves a Bonjour service ("Studio", `_rfb._tcp`) to its host name
/// ("Studio.local."): Screen Sharing needs a host, and a service name is
/// not one. One-shot, on the main queue, given up after `timeout`.
@MainActor
enum BonjourResolver {
  /// A Mac on the local network answers in well under a second; one that
  /// has gone to sleep or left never answers.
  static let timeout: Duration = .seconds(3)

  static func hostName(service name: String, type: String, domain: String = "local.") async
    -> String?
  {
    await withCheckedContinuation { continuation in
      let request = Request(continuation: continuation)
      request.start(name: name, type: type, domain: domain)
      Task { @MainActor in
        try? await Task.sleep(for: timeout)
        request.finish(nil)
      }
    }
  }

  /// One resolve: the reply and the timeout race, the first one finishes
  /// it (main actor, so the one-shot gate needs no lock). The timeout task
  /// holds the request until it fires, so `finish` never runs on a freed one.
  @MainActor
  private final class Request {
    private var continuation: CheckedContinuation<String?, Never>?
    private var reference: DNSServiceRef?

    init(continuation: CheckedContinuation<String?, Never>) {
      self.continuation = continuation
    }

    func start(name: String, type: String, domain: String) {
      // The service keeps the request alive until it finishes (balanced in `finish`).
      let context = Unmanaged.passRetained(self).toOpaque()
      let status = DNSServiceResolve(
        &reference, 0, 0, name, type, domain,
        { _, _, _, error, _, host, _, _, _, context in
          guard let context else { return }
          let request = Unmanaged<Request>.fromOpaque(context).takeUnretainedValue()
          let found = error == kDNSServiceErr_NoError ? host.map { String(cString: $0) } : nil
          MainActor.assumeIsolated { request.finish(found) }
        }, context)
      guard status == kDNSServiceErr_NoError, let reference else {
        Unmanaged<Request>.fromOpaque(context).release()
        reference = nil
        finishWithoutService(nil)
        return
      }
      DNSServiceSetDispatchQueue(reference, .main)
    }

    func finish(_ host: String?) {
      guard continuation != nil else { return }
      if let reference {
        DNSServiceRefDeallocate(reference)
        self.reference = nil
        Unmanaged.passUnretained(self).release()
      }
      finishWithoutService(host)
    }

    private func finishWithoutService(_ host: String?) {
      continuation?.resume(returning: host)
      continuation = nil
    }
  }
}
