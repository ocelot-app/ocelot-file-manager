import Foundation

/// What `ArchiveEdits` tells and asks the user.
extension ArchiveEdits {
  static func updatingTitle(_ record: Record) -> String {
    String(
      localized: "Updating “\(NameDirection.isolated(record.archiveFile.lastPathComponent))”")
  }

  static func updatedText(_ record: Record) -> String {
    String(
      localized:
        "“\(NameDirection.isolated(record.name))” was updated in “\(NameDirection.isolated(record.archiveFile.lastPathComponent))”."
    )
  }

  static func savedText(_ saved: URL) -> String {
    String(
      localized:
        "The changed file was saved as “\(NameDirection.isolated(saved.lastPathComponent))” in “\(NameDirection.isolated(saved.deletingLastPathComponent().lastPathComponent))”."
    )
  }

  static func chooseFolderText(_ record: Record, failed folder: URL) -> String {
    String(
      localized:
        "“\(NameDirection.isolated(record.name))” could not be saved in “\(NameDirection.isolated(folder.lastPathComponent))”. Choose another folder."
    )
  }
}

extension ArchiveEdits.UpdateQuestion {
  var title: String {
    String(
      localized:
        "“\(NameDirection.isolated(name))” was changed. Update it in “\(NameDirection.isolated(archiveName))”?"
    )
  }

  var message: String {
    let loss = String(localized: "If you do not update the archive, the changes will be lost.")
    guard breaksSignature else { return loss }
    let signature = String(
      localized: "The archive is signed: after the update its signature is no longer valid.")
    return loss + "\n\n" + signature
  }
}

extension ArchiveEdits.SaveQuestion {
  var title: String {
    String(
      localized:
        "“\(NameDirection.isolated(name))” was changed, but “\(NameDirection.isolated(archiveName))” cannot be updated."
    )
  }

  var message: String {
    let offer = String(
      localized:
        "Save the changed file in the archive’s folder? If you do not save it, the changes will be lost."
    )
    return reason + "\n\n" + offer
  }
}
