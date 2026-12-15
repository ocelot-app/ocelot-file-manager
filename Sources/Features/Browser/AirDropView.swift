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
    .dropDestination(for: DroppedItems.self) { items, _ in
      let urls = DroppedItems.merge(items).urls
      Task { await send(urls) }
      return !urls.isEmpty
    } isTargeted: {
      targeted = $0
    }
  }

  private func send(_ urls: [URL]) async {
    guard !urls.isEmpty else { return }
    problem = nil
    do {
      guard let local = try await model.localURLs(for: urls, retry: {}) else { return }
      if !AirDropService.send(local) {
        problem = String(
          localized: "AirDrop is not available. Check that Wi-Fi and Bluetooth are on.")
      }
    } catch {
      problem = String(localized: "Couldn’t prepare the files: \(ErrorText.message(for: error))")
    }
  }
}
