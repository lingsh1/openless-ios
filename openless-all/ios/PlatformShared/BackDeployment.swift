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

extension View {
  @ViewBuilder
  func openLessHiddenTabBar() -> some View {
    if #available(iOS 16.0, *) {
      toolbar(.hidden, for: .tabBar)
    } else {
      self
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
        UIPasteboard.general.url = item
      } label: {
        label()
      }
    }
  }
}
