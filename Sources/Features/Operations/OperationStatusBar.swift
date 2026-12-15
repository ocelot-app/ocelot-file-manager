import SwiftUI

/// Bottom strip: progress + Cancel while an operation runs; with copies or
/// moves in line, how many wait and Cancel All.
struct OperationStatusBar: View {
  let center: OperationCenter

  var body: some View {
    if center.isRunning {
      HStack(spacing: 10) {
        ProgressView(value: center.progress.fraction)
          .frame(maxWidth: 220)
        Text(center.progressText)
          .font(.callout)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer()
        if !center.waiting.isEmpty {
          Text("Waiting: \(center.waiting.count)")
            .font(.callout)
            .foregroundStyle(.secondary)
            .help(center.waiting.map(\.title).joined(separator: "\n"))
          Button("Cancel All") { center.cancelAll() }
            .controlSize(.small)
        }
        Button("Cancel") { center.cancel() }
          .controlSize(.small)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(.bar)
    }
  }
}
