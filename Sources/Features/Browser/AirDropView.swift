import SwiftUI

/// The AirDrop place: a drop zone and "Choose Files…", both
/// handing the files to the system's AirDrop sheet. Items on a server or in
/// an archive are made local first, as for Quick Look.
struct AirDropView: View {
  let model: PaneModel
  @State private var targeted = false
  @State private var problem: String?

  var body: some View {
    VStack(spacing: 14) {
      Image(systemName: "dot.radiowaves.left.and.right")
        .font(.system(size: 54, weight: .light))
        .foregroundStyle(Color.accentColor)
      Text("Drop files here to send them with AirDrop").font(.title3)
      Text(
        "Choose a nearby Mac, iPhone or iPad in the window that opens. Files sent to this Mac arrive in Downloads."
      )
      .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(
        maxWidth: 380)
      Button("Choose Files…") {
        Task {
          let urls = await PanelService.chooseFiles(
            title: String(localized: "Send with AirDrop"), prompt: String(localized: "Send"))
          await send(urls)
        }
      }
      if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
    }
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(
      RoundedRectangle(cornerRadius: 14).strokeBorder(
        Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8])
      )
      .opacity(targeted ? 1 : 0.35).padding(24)
    )
    .onDrop(of: DragDrop.fileTypes, isTargeted: $targeted) { providers in
      DragDrop.receive(providers) { dropped in Task { await send(dropped.urls) } }
      return true
    }
  }

  private func send(_ urls: [URL]) async {
    guard !urls.isEmpty else { return }
    problem = nil
    do {
      // After the password of a protected archive the same items are sent.
      let retry = { _ = Task { await send(urls) } }
      guard let local = try await model.localURLs(for: urls, retry: retry) else { return }
      switch AirDropService.send(local) {
      case .sent: break
      case .unavailable:
        problem = String(
          localized: "AirDrop is not available. Check that Wi-Fi and Bluetooth are on.")
      case .itemsRefused:
        problem = String(localized: "These items cannot be sent with AirDrop.")
      }
    } catch {
      problem = String(localized: "Couldn’t prepare the files: \(ErrorText.message(for: error))")
    }
  }
}
