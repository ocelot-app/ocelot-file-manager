import SwiftUI

/// Settings ▸ Sidebar: the Favorites bookmarks, the roots of the
/// tree — shown or hidden, dragged into the user's order — and a few options.
struct SidebarSettingsView: View {
  @Environment(FavoritesStore.self) private var favorites
  @AppStorage(AppSettings.Key.sidebarOrder) private var orderRaw = ""
  @AppStorage(AppSettings.Key.sidebarHidden) private var hiddenRaw = SidebarLayout.hiddenSetting(
    SidebarItem.hiddenByDefault)
  @AppStorage(AppSettings.Key.cloudAppFolders) private var cloudAppFolders = true
  @AppStorage(AppSettings.Key.recentDays) private var recentDays = PlaceProvider.defaultRecentDays
  @AppStorage(AppSettings.Key.sidebarTextTags) private var showsTextTags = true
  @AppStorage(AppSettings.Key.sidebarIconStyle) private var iconStyle = SidebarPalette.Style.colored
    .rawValue

  var body: some View {
    Form {
      Section {
        List {
          ForEach(SidebarLayout.order(from: orderRaw)) { item in
            Toggle(isOn: visibility(of: item)) {
              Label(item.title, systemImage: item.symbol)
            }
          }
          .onMove { source, destination in
            var order = SidebarLayout.order(from: orderRaw)
            order.move(fromOffsets: source, toOffset: destination)
            orderRaw = SidebarLayout.orderSetting(order)
          }
        }
        .frame(minHeight: 260)
      } header: {
        Text("Sidebar items")
      } footer: {
        Text(
          "Drag to change the order. External disks and cloud storage appear while they are connected."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Section("Favorites") {
        List {
          ForEach(favorites.favorites) { favorite in
            Label(favorite.name, systemImage: favorite.symbol)
          }
          .onMove { favorites.move(fromOffsets: $0, toOffset: $1) }
          .onDelete { offsets in
            offsets.map { favorites.favorites[$0].id }.forEach(favorites.remove)
          }
        }
        .frame(minHeight: 120)
        Button("Restore Default Favorites") { favorites.restoreDefaults() }
          .disabled(!favorites.lacksDefaults)
      }
      Section("Options") {
        Picker("Icons", selection: $iconStyle) {
          ForEach(SidebarPalette.Style.allCases) { style in Text(style.title).tag(style.rawValue) }
        }
        Toggle("Show the apps’ folders in iCloud Drive", isOn: $cloudAppFolders)
          .onChange(of: cloudAppFolders) { _, shown in CloudDrive.listsAppFolders = shown }
        Picker("Recents shows files opened in the last", selection: $recentDays) {
          ForEach(AppSettings.recentDayChoices, id: \.self) { days in Text("\(days) days").tag(days)
          }
        }
        Toggle("Show text tags as well as colour tags", isOn: $showsTextTags)
      }
    }
    .formStyle(.grouped)
  }

  private func visibility(of item: SidebarItem) -> Binding<Bool> {
    Binding(
      get: { !SidebarLayout.hidden(from: hiddenRaw).contains(item) },
      set: { shown in
        var hidden = SidebarLayout.hidden(from: hiddenRaw)
        if shown { hidden.remove(item) } else { hidden.insert(item) }
        hiddenRaw = SidebarLayout.hiddenSetting(hidden)
      })
  }
}
