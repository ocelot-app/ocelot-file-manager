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

  static func notUpdatedText(_ record: Record, because error: Error) -> String {
    String(
      localized:
        "“\(NameDirection.isolated(record.name))” was not updated in “\(NameDirection.isolated(record.archiveFile.lastPathComponent))”: \(ErrorText.message(for: error))"
    )
  }

  static func savedText(_ saved: URL) -> String {
    String(
      localized:
        "The changed file was saved as “\(NameDirection.isolated(saved.lastPathComponent))” in “\(NameDirection.isolated(saved.deletingLastPathComponent().lastPathComponent))”."
    )
  }

  static func waitingForDiskText(_ disk: String) -> String {
    String(
      localized:
        "Changed files from archives on “\(NameDirection.isolated(disk))” wait until that disk is connected."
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
    String(localized: "If you do not update the archive, the changes will be lost.")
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
