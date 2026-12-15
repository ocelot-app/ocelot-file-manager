import Foundation

/// What `RemoteEdits` tells the user.
extension RemoteEdits {
  enum Failure: Error, Equatable, LocalizedError {
    case sizeDiffers(String)

    var errorDescription: String? {
      switch self {
      case .sizeDiffers(let name):
        return String(
          localized:
            "After the upload the server’s “\(NameDirection.isolated(name))” has another size than the file sent. Someone may have written it at the same moment, or the upload was cut short."
        )
      }
    }
  }

  static func uploadedText(_ item: Item, as name: String) -> String {
    String(
      localized:
        "“\(NameDirection.isolated(item.name))” was uploaded as “\(NameDirection.isolated(name))”."
    )
  }

  static func uploadedText(_ item: Item) -> String {
    String(
      localized:
        "“\(NameDirection.isolated(item.name))” was uploaded to “\(NameDirection.isolated(item.remote.host ?? ""))”."
    )
  }

  /// What quitting would leave behind, nil when nothing: the copies stay
  /// and are listed again at the next launch, but until then the server
  /// does not have the changes.
  var quitWarning: String? {
    guard let first = items.first else { return nil }
    if items.count == 1 {
      return String(
        localized:
          "“\(NameDirection.isolated(first.name))” has changes that are not on the server. Ocelot keeps the changed copy and lists it again when it opens."
      )
    }
    return String(
      localized:
        "Files opened from servers have changes that are not on the server (\(items.count)). Ocelot keeps the changed copies and lists them again when it opens."
    )
  }
}

extension RemoteVersion {
  /// A server that names no ETag, size or date for a file: nothing a later
  /// answer could be compared with.
  var tellsNothing: Bool { etag == nil && size == nil && modified == nil }
}
