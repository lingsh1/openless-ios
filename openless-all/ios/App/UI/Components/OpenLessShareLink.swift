import SwiftUI
import UIKit

@MainActor
private func openLessPresentShareSheet(for item: URL) -> Bool {
  let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
  let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
  var presenter = window?.rootViewController
  while let presented = presenter?.presentedViewController {
    presenter = presented
  }
  guard let presenter, presenter.viewIfLoaded?.window != nil else { return false }
  let activity = UIActivityViewController(activityItems: [item], applicationActivities: nil)
  if let popover = activity.popoverPresentationController {
    popover.sourceView = presenter.view
    popover.sourceRect = CGRect(
      x: presenter.view.bounds.midX,
      y: presenter.view.bounds.maxY,
      width: 1,
      height: 1
    )
    popover.permittedArrowDirections = []
  }
  presenter.present(activity, animated: true)
  VoiceDiagnostics.record("ios15_share_sheet_presented", fields: ["opened": "true"])
  return true
}

struct OpenLessShareLink<Label: View>: View {
  let item: URL
  private let label: () -> Label

  init(item: URL, @ViewBuilder label: @escaping () -> Label) {
    self.item = item
    self.label = label
  }

  @ViewBuilder
  var body: some View {
    if #available(iOS 16.0, *) {
      ShareLink(item: item, label: label)
    } else {
      Button {
        if !openLessPresentShareSheet(for: item) {
          UIPasteboard.general.url = item
          VoiceDiagnostics.record("ios15_share_sheet_fallback_copy", fields: ["copied": "true"])
        }
      } label: {
        label()
      }
    }
  }
}
