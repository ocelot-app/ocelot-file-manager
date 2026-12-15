// Probes whether a folder delivers kqueue events — the question Ocelot's
// network-volume design depends on (docs/SMB_LIVE_UPDATES.md). Read-only: it
// opens folders with O_EVTONLY and prints what arrives; it never writes.
//
//   xcrun swift scripts/kqueue-probe.swift /Volumes/share/folder [seconds] [--subfolders]
//
// Change things in that folder FROM ANOTHER COMPUTER (a change made from this
// Mac is seen by its own kernel and proves nothing about the server). With
// --subfolders every immediate subfolder is watched too, to see when smbfs runs
// out of change-notify slots and quietly falls back to its own polling (events
// for those folders then arrive late, in batches).
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let watchSubfolders = arguments.contains("--subfolders")
let positional = arguments.filter { !$0.hasPrefix("--") }
guard let root = positional.first else {
  print("usage: xcrun swift scripts/kqueue-probe.swift <folder> [seconds] [--subfolders]")
  exit(2)
}
let defaultSeconds = 300.0
let seconds = positional.dropFirst().first.flatMap(Double.init) ?? defaultSeconds
let started = Date()
// Line-buffered even into a file, so a log can be read while the probe runs.
setvbuf(stdout, nil, _IOLBF, 0)

// Wall-clock time lines events up with a timed script run on the other computer.
let clock: DateFormatter = {
  let formatter = DateFormatter()
  formatter.dateFormat = "HH:mm:ss.SS"
  return formatter
}()

func elapsed() -> String {
  let now = Date()
  return clock.string(from: now) + String(format: " %8.2fs", now.timeIntervalSince(started))
}

func fileSystemType(_ path: String) -> String {
  var info = statfs()
  guard statfs(path, &info) == 0 else { return "unknown (\(String(cString: strerror(errno))))" }
  return withUnsafePointer(to: &info.f_fstypename) {
    $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
  }
}

func describe(_ event: DispatchSource.FileSystemEvent) -> String {
  let names: [(DispatchSource.FileSystemEvent, String)] = [
    (.write, "write"), (.extend, "extend"), (.attrib, "attrib"), (.link, "link"),
    (.rename, "rename"), (.delete, "delete"), (.revoke, "revoke"),
  ]
  return names.filter { event.contains($0.0) }.map(\.1).joined(separator: ",")
}

var sources: [DispatchSourceFileSystemObject] = []

func watch(_ path: String) {
  let opening = Date()
  let fd = open(path, O_EVTONLY)
  let openTime = Date().timeIntervalSince(opening) * 1000
  guard fd >= 0 else {
    print("\(elapsed())  open FAILED \(path): \(String(cString: strerror(errno)))")
    return
  }
  let source = DispatchSource.makeFileSystemObjectSource(
    fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .link, .rename, .delete, .revoke],
    queue: .main)
  source.setEventHandler { [weak source] in
    guard let source else { return }
    print("\(elapsed())  \(describe(source.data))  \(path)")
  }
  source.setCancelHandler { close(fd) }
  source.resume()
  sources.append(source)
  print(String(format: "%@  watching (open took %.0f ms)  %@", elapsed(), openTime, path))
}

print("file system: \(fileSystemType(root))")
watch(root)
if watchSubfolders {
  let url = URL(fileURLWithPath: root, isDirectory: true)
  let children =
    (try? FileManager.default.contentsOfDirectory(
      at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
  for child in children
  where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
    watch(child.path)
  }
}
print("listening for \(Int(seconds)) s — change files from another computer now (Ctrl+C stops)")
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
  for source in sources { source.cancel() }
  exit(0)
}
dispatchMain()
