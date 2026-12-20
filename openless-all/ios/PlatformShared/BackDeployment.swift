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

struct OpenLessNavigationStackWithPath<Data: Hashable, Content: View>: View {
  private let path: Binding<[Data]>
  private let content: () -> Content

  init(path: Binding<[Data]>, @ViewBuilder content: @escaping () -> Content) {
    self.path = path
    self.content = content
  }

  @ViewBuilder
  var body: some View {
    if #available(iOS 16.0, *) {
      NavigationStack(path: path) { content() }
    } else {
      NavigationView { content() }
    }
  }
}

extension View {
  @ViewBuilder
  func openLessNavigationDestination<Data: Hashable, Destination: View>(
    for data: Data.Type,
    @ViewBuilder destination: @escaping (Data) -> Destination
  ) -> some View {
    if #available(iOS 16.0, *) {
      navigationDestination(for: data, destination: destination)
    } else {
      self
    }
  }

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
