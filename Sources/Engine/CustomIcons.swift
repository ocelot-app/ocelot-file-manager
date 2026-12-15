import Foundation

/// The custom icon of a file or folder as macOS stores it, so a
/// change can be undone without AppKit: a "has custom icon" Finder flag,
/// plus the icon data — a file's resource fork, or the hidden `Icon\r` file
/// inside a folder. Setting a NEW icon is NSWorkspace's job (Services);
/// this only snapshots and restores what is on disk.
public struct CustomIconState: Equatable, Sendable {
  public var hasCustomIcon: Bool
  /// A file's resource fork (where its icon lives); nil for folders or when absent.
  public var resourceFork: Data?
  /// A folder's `Icon\r` file: its resource fork and Finder info; nil when absent.
  public var iconFile: IconFile?

  public struct IconFile: Equatable, Sendable {
    public var resourceFork: Data?
    public var finderInfo: Data?
  }

  public static let none = CustomIconState(hasCustomIcon: false, resourceFork: nil, iconFile: nil)
}

public enum CustomIconError: Error, Equatable {
  /// The icon data is larger than an icon ever is: not snapshotted.
  case tooLarge(URL)
  case unsupported(URL)
}

public enum CustomIcons {
  static let finderInfoName = "com.apple.FinderInfo"
  static let resourceForkName = "com.apple.ResourceFork"
  /// The hidden file that holds a folder's icon ("Icon" + carriage return).
  public static let folderIconFileName = "Icon\r"
  /// A full .icns tops out around 2 MB; anything far larger is not an icon.
  static let maxIconBytes = 16 * 1_024 * 1_024
  /// Finder flags live at bytes 8–9 of FinderInfo (big-endian); this is kHasCustomIcon.
  private static let hasCustomIconFlag: UInt16 = 0x0400
  private static let finderInfoLength = 32
  private static let flagsOffset = 8

  public static func hasCustomIcon(_ url: URL) -> Bool {
    guard let info = try? xattr(finderInfoName, of: url.path), info.count >= flagsOffset + 2 else {
      return false
    }
    return flags(in: info) & hasCustomIconFlag != 0
  }

  /// Everything needed to put the current icon back later. Blocking.
  public static func snapshot(_ url: URL) throws -> CustomIconState {
    var state = CustomIconState(hasCustomIcon: hasCustomIcon(url), resourceFork: nil, iconFile: nil)
    if isDirectory(url) {
      let iconPath = url.appendingPathComponent(folderIconFileName).path
      if FileManager.default.fileExists(atPath: iconPath) {
        state.iconFile = .init(
          resourceFork: try xattr(resourceForkName, of: iconPath),
          finderInfo: try xattr(finderInfoName, of: iconPath))
      }
    } else {
      state.resourceFork = try xattr(resourceForkName, of: url.path)
    }
    return state
  }

  /// Puts `state` back exactly. Blocking.
  public static func restore(_ state: CustomIconState, to url: URL) throws {
    if isDirectory(url) {
      try restoreIconFile(state.iconFile, in: url)
    } else {
      try setXattr(resourceForkName, state.resourceFork, on: url.path)
    }
    try setFlag(state.hasCustomIcon, on: url)
  }

  // MARK: Internals

  private static func restoreIconFile(_ iconFile: CustomIconState.IconFile?, in folder: URL) throws
  {
    let iconURL = folder.appendingPathComponent(folderIconFileName)
    guard let iconFile else {
      if FileManager.default.fileExists(atPath: iconURL.path) {
        try FileManager.default.removeItem(at: iconURL)
      }
      return
    }
    if !FileManager.default.fileExists(atPath: iconURL.path) {
      try Data().write(to: iconURL, options: .withoutOverwriting)
    }
    try setXattr(resourceForkName, iconFile.resourceFork, on: iconURL.path)
    try setXattr(finderInfoName, iconFile.finderInfo, on: iconURL.path)
  }

  private static func setFlag(_ on: Bool, on url: URL) throws {
    var info = try xattr(finderInfoName, of: url.path) ?? Data(count: finderInfoLength)
    if info.count < finderInfoLength { info.append(Data(count: finderInfoLength - info.count)) }
    let current = flags(in: info)
    let updated = on ? current | hasCustomIconFlag : current & ~hasCustomIconFlag
    info[flagsOffset] = UInt8(updated >> 8)
    info[flagsOffset + 1] = UInt8(updated & 0xFF)
    // All zero means "no Finder info": remove it rather than store 32 zero bytes.
    try setXattr(finderInfoName, info.allSatisfy { $0 == 0 } ? nil : info, on: url.path)
  }

  private static func flags(in info: Data) -> UInt16 {
    UInt16(info[info.startIndex + flagsOffset]) << 8
      | UInt16(info[info.startIndex + flagsOffset + 1])
  }

  private static func isDirectory(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
  }

  /// The attribute's bytes, nil when it is absent. Larger than an icon ever
  /// is → an error, never "absent": restoring "absent" would delete it.
  /// Links are not followed.
  static func xattr(_ name: String, of path: String) throws -> Data? {
    let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
    if size < 0 {
      if errno == ENOATTR { return nil }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    guard size <= maxIconBytes else { throw CustomIconError.tooLarge(URL(fileURLWithPath: path)) }
    var data = Data(count: size)
    let read = data.withUnsafeMutableBytes { buffer in
      getxattr(path, name, buffer.baseAddress, size, 0, XATTR_NOFOLLOW)
    }
    guard read == size else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) }
    return data
  }

  /// Sets the attribute, or removes it for nil (absent already is fine).
  static func setXattr(_ name: String, _ value: Data?, on path: String) throws {
    let result: Int32
    if let value {
      result = value.withUnsafeBytes { buffer in
        setxattr(path, name, buffer.baseAddress, value.count, 0, XATTR_NOFOLLOW)
      }
    } else {
      result = removexattr(path, name, XATTR_NOFOLLOW)
      if result != 0, errno == ENOATTR { return }
    }
    guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  }
}
