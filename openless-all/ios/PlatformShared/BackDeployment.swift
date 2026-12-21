import Foundation
import SwiftUI
import UIKit

/// SwiftUI compatibility shims for the iOS 15 deployment floor.
/// Newer navigation and presentation APIs remain available when running on newer systems.
struct OpenLessNavigationStack<Content: View>: View {
  private let content: () -> Content

  init(@ViewBuilder content: @escaping () -> Content) {
    self.content = content
  }

  @ViewBuilder
  var body: some View {
    if #available(iOS 16.0, *) {
      NavigationStack { content() }
    } else {
      NavigationView { content() }
    }
  }
}

struct OpenLessNavigationStackWithPath<Data: Hashable, Content: View, Destination: View>: View {
  private let path: Binding<[Data]>
  private let content: () -> Content
  private let destination: (Data) -> Destination

  init(
    path: Binding<[Data]>,
    @ViewBuilder content: @escaping () -> Content,
    @ViewBuilder destination: @escaping (Data) -> Destination
  ) {
    self.path = path
    self.content = content
    self.destination = destination
  }

  @ViewBuilder
  var body: some View {
    if #available(iOS 16.0, *) {
      NavigationStack(path: path) {
        content().navigationDestination(for: Data.self, destination: destination)
      }
    } else {
      NavigationView {
        content().background(legacyRouteLink(at: 0))
      }
      .navigationViewStyle(StackNavigationViewStyle())
    }
  }

  // Recursive links need a concrete return type to keep the view type finite.
  private func legacyRouteLink(at index: Int) -> AnyView {
    guard index < path.wrappedValue.count else {
      return AnyView(EmptyView())
    }
    return AnyView(
      NavigationLink(
        destination: destination(path.wrappedValue[index])
          .background(legacyRouteLink(at: index + 1)),
        isActive: routeIsActive(at: index)
      ) {
        EmptyView()
      }
      .hidden()
    )
  }

  private func routeIsActive(at index: Int) -> Binding<Bool> {
    Binding(
      get: { path.wrappedValue.count > index },
      set: { isActive in
        guard !isActive, path.wrappedValue.count > index else { return }
        path.wrappedValue = Array(path.wrappedValue.prefix(index))
      }
    )
  }
}

#if os(iOS)
/// iOS 15 has no SwiftUI `.toolbar(.hidden, for: .tabBar)`. Hide the native
/// UITabBar directly so the custom bottom dock does not overlap it.
private struct OpenLessLegacyTabBarHider: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Controller {
    Controller()
  }

  func updateUIViewController(_ uiViewController: Controller, context: Context) {
    uiViewController.hideTabBarIfNeeded()
  }

  final class Controller: UIViewController {
    private weak var cachedTabBar: UITabBar?
    private var didReport = false

    override func loadView() {
      let view = UIView(frame: .zero)
      view.backgroundColor = .clear
      view.isUserInteractionEnabled = false
      self.view = view
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      hideTabBarIfNeeded()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      hideTabBarIfNeeded()
    }

    func hideTabBarIfNeeded() {
      if cachedTabBar?.window == nil {
        cachedTabBar = nil
      }
      guard cachedTabBar == nil else {
        applyHiddenState(to: cachedTabBar!)
        return
      }
      var source = "none"
      var found: UITabBar?
      var controller: UIViewController? = self
      while let current = controller {
        if let tabController = current as? UITabBarController {
          found = tabController.tabBar
          source = "tabController"
          break
        }
        controller = current.parent
      }
      if found == nil, let root = view.window?.rootViewController {
        found = Self.findTabBar(in: root)
        if found != nil { source = "controllerTree" }
      }
      if found == nil, let rootView = view.window {
        found = Self.findTabBar(in: rootView)
        if found != nil { source = "viewTree" }
      }
      guard let found else { return }
      cachedTabBar = found
      applyHiddenState(to: found)
      if !didReport {
        didReport = true
        reportHiddenTabBar(source: source, tabBar: found)
      }
    }

    private func reportHiddenTabBar(source: String, tabBar: UITabBar) {
      #if OPENLESS_HOST_APP
      VoiceDiagnostics.record(
        "ios15_tabbar_hidden",
        fields: [
          "source": source,
          "frame": String(format: "%.1fx%.1f", tabBar.bounds.width, tabBar.bounds.height),
        ]
      )
      #endif
    }

    private func applyHiddenState(to tabBar: UITabBar) {
      if !tabBar.isHidden { tabBar.isHidden = true }
      if tabBar.isUserInteractionEnabled { tabBar.isUserInteractionEnabled = false }
    }

    private static func findTabBar(in controller: UIViewController) -> UITabBar? {
      if let tabController = controller as? UITabBarController { return tabController.tabBar }
      for child in controller.children {
        if let found = findTabBar(in: child) { return found }
      }
      return nil
    }

    private static func findTabBar(in view: UIView) -> UITabBar? {
      if let tabBar = view as? UITabBar { return tabBar }
      for child in view.subviews {
        if let found = findTabBar(in: child) { return found }
      }
      return nil
    }
  }
}
#endif

extension View {
  @ViewBuilder
  func openLessHiddenTabBar() -> some View {
    if #available(iOS 16.0, *) {
      toolbar(.hidden, for: .tabBar)
    } else {
      #if os(iOS)
      background(
        OpenLessLegacyTabBarHider()
          .frame(width: 0, height: 0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      )
      #else
      self
      #endif
    }
  }

  @ViewBuilder
  func openLessNavigationBarBackgroundAutomatic() -> some View {
    if #available(iOS 16.0, *) {
      toolbarBackground(.automatic, for: .navigationBar)
    } else {
      self
    }
  }

  @ViewBuilder
  func openLessNavigationBarBackgroundHidden() -> some View {
    if #available(iOS 16.0, *) {
      toolbarBackground(.hidden, for: .navigationBar)
    } else {
      self
    }
  }

  @ViewBuilder
  func openLessScrollContentBackgroundHidden() -> some View {
    if #available(iOS 16.0, *) {
      scrollContentBackground(.hidden)
    } else {
      self
    }
  }

  @ViewBuilder
  func openLessInteractiveKeyboardDismissal() -> some View {
    if #available(iOS 16.0, *) {
      scrollDismissesKeyboard(.interactively)
    } else {
      self
    }
  }

  @ViewBuilder
  func openLessMediumSheet() -> some View {
    if #available(iOS 16.0, *) {
      presentationDetents([.medium])
    } else {
      self
    }
  }

  @ViewBuilder
  func openLessMediumLargeSheet() -> some View {
    if #available(iOS 16.0, *) {
      presentationDetents([.medium, .large])
    } else {
      self
    }
  }

  @ViewBuilder
  func openLessReservedLineLimit(_ lines: Int, font: Font = .caption) -> some View {
    if #available(iOS 16.0, *) {
      lineLimit(lines, reservesSpace: true)
    } else {
      ZStack(alignment: .topLeading) {
        Text(String(repeating: "\n", count: max(0, lines - 1)) + " ")
          .font(font)
          .lineLimit(lines)
          .fixedSize(horizontal: false, vertical: true)
          .hidden()
          .accessibilityHidden(true)
        self.lineLimit(lines)
      }
    }
  }

  @ViewBuilder
  func openLessNumericContentTransition(reduceMotion: Bool = false) -> some View {
    if #available(iOS 17.0, *) {
      contentTransition(reduceMotion ? .identity : .numericText())
    } else {
      self
    }
  }
}

#if OPENLESS_HOST_APP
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
#endif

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
        #if OPENLESS_HOST_APP
        if !openLessPresentShareSheet(for: item) {
          UIPasteboard.general.url = item
          VoiceDiagnostics.record("ios15_share_sheet_fallback_copy", fields: ["copied": "true"])
        }
        #else
        UIPasteboard.general.url = item
        #endif
      } label: {
        label()
      }
    }
  }
}
