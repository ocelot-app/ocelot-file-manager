import Foundation

/// A plugin packed for sharing: its folder as a zip named
/// `<name>.ocelotplugin`. The app owns the type (Info.plist), so a
/// double-click hands the file to Install Plugin…, which checks and shows it
/// before anything is installed. A plain zip or folder installs as well.
public enum PluginPackage {
  public static let fileExtension = "ocelotplugin"
  /// Declared in Info.plist (`UTExportedTypeDeclarations`).
  public static let typeIdentifier = "app.getocelot.ocelotplugin"

  /// The extension in any case: FAT volumes and tools on other systems may
  /// write it in capitals.
  public static func isPackage(_ url: URL) -> Bool {
    url.isFileURL && url.pathExtension.lowercased() == fileExtension
  }
}
