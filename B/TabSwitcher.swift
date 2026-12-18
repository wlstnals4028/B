import SwiftUI
import UIKit

struct TabSwitcher: View {
  static let rowHeight: CGFloat = 60
  static let maximumCenteredHeight = rowHeight * 7

  let tabs: [BrowserTab]
  let selectedTabID: UUID
  @Binding var previewTabID: UUID?
  let onSelect: (UUID) -> Void
  let onEdit: (UUID) -> Void
  let onDismiss: () -> Void
  let onScrollCommit: (UUID) -> Void
  let previewMotion: TabPreviewMotion

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var centeredID: UUID?
  @State private var isScrolling = false
  @State private var didScrollByTouch = false
  @State private var releasedTabID: UUID?
  @State private var haptics: UISelectionFeedbackGenerator?
  private let additionalTopRows = 1
  private let additionalBottomRows = 1

  var body: some View {
    GeometryReader { geometry in
      ScrollViewReader { position in
        decoratedScrollView(height: geometry.size.height)
          .frame(height: geometry.size.height + Self.rowHeight * CGFloat(additionalTopRows + additionalBottomRows))
          .offset(y: -Self.rowHeight * CGFloat(additionalTopRows))
          .onAppear { centerSelectedTab(using: position, preservingPreview: true) }
          .onChange(of: selectedTabID) { _, _ in
            guard !isScrolling else { return }
            centerSelectedTab(using: position)
          }
          .onChange(of: tabs.map(\.id)) { oldIDs, newIDs in
            guard oldIDs.contains(where: { !newIDs.contains($0) }) else { return }
            // A previewed tab can close without changing selectedTabID.
            // Recenter after removal and discard any pending scroll release.
            isScrolling = false
            didScrollByTouch = false
            releasedTabID = nil
            previewMotion.reset(reduceMotion: reduceMotion)
            centerSelectedTab(using: position)
          }
          .onChange(of: geometry.size.height) { _, _ in
            guard !isScrolling else { return }
            centerSelectedTab(using: position, preservingPreview: true)
          }
          .onChange(of: releasedTabID) { _, id in
            guard let id else { return }
            // Cancel inertial travel and center the tab under the finger at
            // release. Later deceleration events must not change that choice.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { position.scrollTo(id, anchor: .center) }
          }
      }
    }
    .onChange(of: centeredID, centeredTabChanged)
    .onDisappear { previewMotion.cancel() }
  }

  private func centerSelectedTab(using position: ScrollViewProxy, preservingPreview: Bool = false) {
    let id = preservingPreview ? tabs.first(where: { $0.id == previewTabID })?.id ?? selectedTabID : selectedTabID
    centeredID = id
    previewTabID = id
    position.scrollTo(id, anchor: .center)
  }

  private func decoratedScrollView(height: CGFloat) -> some View {
    let restingHeight: CGFloat = min(height, Self.maximumCenteredHeight)
    let expandedHeight = height + Self.rowHeight * CGFloat(additionalTopRows + additionalBottomRows)
    let visibleHeight: CGFloat = isScrolling ? expandedHeight : restingHeight

    return tabScrollView(height: height)
      .mask {
        // Fade moving rows into the preview before they reach the clipped edge.
        TabListMask(visibleHeight: visibleHeight, fadeHeight: isScrolling ? Self.rowHeight : Self.rowHeight / 2)
          .frame(height: expandedHeight)
      }
      .overlay {
        if !isScrolling {
          emptyAreaOverlay(height: height, restingHeight: restingHeight)
            .frame(height: height)
        }
      }
      .overlay(alignment: .top) {
        if !isScrolling {
          Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss)
            .frame(height: Self.rowHeight * CGFloat(additionalTopRows))
        }
      }
      .overlay(alignment: .bottom) {
        if !isScrolling {
          Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss)
            .frame(height: Self.rowHeight * CGFloat(additionalBottomRows))
        }
      }
      .onScrollPhaseChange { oldPhase, phase, context in
        scrollPhaseChanged(from: oldPhase, to: phase,
                           offset: context.geometry.contentOffset.y + context.geometry.contentInsets.top)
      }
  }

  private func tabScrollView(height: CGFloat) -> some View {
    ScrollView(.vertical) {
      LazyVStack(spacing: 0) {
        ForEach(tabs) { tab in
          tabRow(tab)
        }
      }
      .scrollTargetLayout()
      // Real content padding lets even the first/last tab sit at the center.
      .padding(.vertical, max(0, (height - Self.rowHeight) / 2))
    }
    .contentMargins(.top, Self.rowHeight * CGFloat(additionalTopRows), for: .scrollContent)
    .contentMargins(.bottom, Self.rowHeight * CGFloat(additionalBottomRows), for: .scrollContent)
    .scrollIndicators(.hidden)
    .scrollTargetBehavior(.viewAligned(limitBehavior: .never, anchor: .center))
    .onScrollGeometryChange(for: CGFloat.self) { geometry in
      // Content insets keep offset zero aligned with the first row.
      let offset = geometry.contentOffset.y + geometry.contentInsets.top
      return offset.rounded()
    } action: { _, offset in
      previewMotion.sample(offset: offset)
      guard releasedTabID == nil, !tabs.isEmpty else { return }
      let index = Int((offset / Self.rowHeight).rounded())
      let boundedIndex = min(max(index, 0), tabs.count - 1)
      let nextID = tabs[boundedIndex].id
      if centeredID != nextID { centeredID = nextID }
    }
  }

  private func tabRow(_ tab: BrowserTab) -> some View {
    let focusID = centeredID ?? selectedTabID
    let focusIndex = tabs.firstIndex(where: { $0.id == focusID }) ?? 0
    let rowIndex = tabs.firstIndex(where: { $0.id == tab.id }) ?? 0
    let clearRowsAbove = isScrolling ? 4 + additionalTopRows : 2
    let clearRowsBelow = isScrolling ? 4 + additionalBottomRows : 2

    return TabSwitcherRow(
      tab: tab,
      isExpanded: isScrolling,
      isSelected: tab.id == focusID,
      isBlurred: rowIndex < focusIndex - clearRowsAbove || rowIndex > focusIndex + clearRowsBelow,
      onActivate: { activateTab(tab.id) },
      onOpen: {
        previewTabID = tab.id
        onSelect(tab.id)
        onDismiss()
      },
      onDismiss: onDismiss
    )
    .id(tab.id)
  }

  private func activateTab(_ id: UUID) {
    let isCurrentTab = id == selectedTabID
    centeredID = id
    previewTabID = id
    if isCurrentTab {
      onEdit(id)
    } else {
      onSelect(id)
      onDismiss()
    }
  }

  private func emptyAreaOverlay(height: CGFloat, restingHeight: CGFloat) -> some View {
    let index: Int = tabs.firstIndex(where: { $0.id == centeredID }) ?? 0
    let outside: CGFloat = max(0, (height - restingHeight) / 2)
    let emptyAbove: CGFloat = max(outside, height / 2 - Self.rowHeight * (CGFloat(index) + 0.5))
    let emptyBelow: CGFloat = max(outside, height / 2 - Self.rowHeight * (CGFloat(tabs.count - index) - 0.5))

    // The mask does not affect hit testing; blank space still dismisses the menu.
    return VStack(spacing: 0) {
      Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss)
        .frame(height: max(0, emptyAbove))
      Spacer(minLength: 0).allowsHitTesting(false)
      Color.clear.contentShape(Rectangle()).onTapGesture(perform: onDismiss)
        .frame(height: max(0, emptyBelow))
    }
  }

  private func scrollPhaseChanged(from oldPhase: ScrollPhase, to phase: ScrollPhase, offset: CGFloat) {
    let startsTouch = phase == .tracking
      || (phase == .interacting && oldPhase != .tracking && oldPhase != .interacting)
    if startsTouch {
      releasedTabID = nil
      didScrollByTouch = false
      previewMotion.begin(at: offset)
      if haptics == nil { haptics = UISelectionFeedbackGenerator() }
      haptics?.prepare()
    }
    if phase == .interacting { didScrollByTouch = true }
    // .decelerating starts when the finger lifts, not when momentum stops.
    if oldPhase == .interacting, phase != .interacting, phase != .tracking,
       didScrollByTouch, !tabs.isEmpty {
      let index = min(max(Int((offset / Self.rowHeight).rounded()), 0), tabs.count - 1)
      // Commit the page already shown in the preview, not a snapping destination.
      let previewID = previewTabID ?? centeredID
      let id = tabs.first(where: { $0.id == previewID })?.id ?? tabs[index].id
      didScrollByTouch = false
      previewMotion.release(at: offset) {
        centeredID = id
        previewTabID = id
        releasedTabID = id
        onScrollCommit(id)
      }
    }
    if phase == .idle, releasedTabID == nil {
      // Moving releases finish in the menu, even after momentum slows to zero.
      // A touch without a drag also stays in the menu.
      previewMotion.reset(reduceMotion: reduceMotion)
    }
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
      isScrolling = phase == .tracking || phase == .interacting || phase == .decelerating || releasedTabID != nil
    }
  }

  private func centeredTabChanged(_ old: UUID?, _ id: UUID?) {
    guard let id, tabs.contains(where: { $0.id == id }) else { return }
    previewTabID = id
    if isScrolling, old != nil, old != id {
      haptics?.selectionChanged()
      haptics?.prepare()
    }
  }
}

private struct TabSwitcherRow: View {
  let tab: BrowserTab
  let isExpanded: Bool
  let isSelected: Bool
  let isBlurred: Bool
  let onActivate: () -> Void
  let onOpen: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    accessibleRow
      // Count neighbors rather than mixing nested scroll-view coordinates.
      .blur(radius: isBlurred ? 3 : 0)
      .opacity(isBlurred ? 0.18 : 1)
  }

  private var showsFullURL: Bool { isExpanded && !tab.isGoogleSearch && !tab.isStartPage }

  private var accessibleRow: some View {
    addressRow
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: accessibilityTitle))
      .accessibilityValue(isSelected ? "선택된 탭" : "탭")
      .accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, onActivate)
      .accessibilityAction(named: Text("탭 열기"), onOpen)
  }

  private var accessibilityTitle: String {
    let address = showsFullURL ? tab.url.browserDisplayAddress : tab.domain
    let title = tab.displayTitle
    return title == tab.domain ? address : "\(title), \(address)"
  }

  private var addressRow: some View {
    TabAddressRow(tab: tab, showsFullURL: showsFullURL, isSelected: isSelected,
                  onActivate: onActivate, onDismiss: onDismiss)
      .opacity(isSelected ? 1 : 0.65)
      .frame(height: TabSwitcher.rowHeight)
      .frame(maxWidth: .infinity)
  }
}

private struct TabListMask: View {
  let visibleHeight: CGFloat
  let fadeHeight: CGFloat

  private var edgeHeight: CGFloat { min(fadeHeight, visibleHeight / 4) }
  private var centerHeight: CGFloat { max(0, visibleHeight - edgeHeight * 2) }

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
        .frame(height: edgeHeight)
      Color.black.frame(height: centerHeight)
      LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
        .frame(height: edgeHeight)
      Spacer(minLength: 0)
    }
  }
}

private struct TabAddressRow: View {
  let tab: BrowserTab
  let showsFullURL: Bool
  let isSelected: Bool
  let onActivate: () -> Void
  let onDismiss: () -> Void

  private var addressAnchor: String { "address-\(tab.id.uuidString)" }

  var body: some View {
    GeometryReader { geometry in
      let parts = tab.addressParts
      let title = tab.displayTitle
      let hasTitle = title != parts.domain
      let titleFont = UIFont.systemFont(ofSize: 22, weight: isSelected ? .semibold : .medium)
      let addressFont = tab.isStartPage ? titleFont : UIFont.systemFont(ofSize: 15)
      let addressOffset: CGFloat = hasTitle ? 14 : 0
      let maxWidth = max(1, geometry.size.width - 88)
      let domainWidth = min(textWidth(parts.domain, font: addressFont), maxWidth)
      let titleWidth = hasTitle ? min(textWidth(title, font: titleFont), maxWidth) : 0
      let minimumWing = max(0, (geometry.size.width - domainWidth) / 2)
      let wingWidth = showsFullURL
        ? max(minimumWing, textWidth(parts.prefix, font: addressFont) + 42,
              textWidth(parts.suffix, font: addressFont) + 12)
        : minimumWing

      ScrollViewReader { position in
        ScrollView(.horizontal) {
          // Equal side columns anchor the domain. Leave room for the wider
          // of the two lines beside the favicon when the URL is collapsed.
          HStack(spacing: 0) {
            HStack(spacing: 8) {
              FaviconView(tab: tab)
                .offset(y: showsFullURL ? addressOffset : 0)
              if showsFullURL {
                Text(verbatim: parts.prefix)
                  .foregroundStyle(.secondary)
                  .offset(y: addressOffset)
              }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.trailing, showsFullURL ? 0 : 8 + max(0, titleWidth - domainWidth) / 2)
            .tabTapTarget(onActivate)
            .frame(width: wingWidth, alignment: .trailing)

            Text(verbatim: parts.domain)
              .frame(width: domainWidth)
              .offset(y: addressOffset)
              .tabTapTarget(onActivate)
              .id(addressAnchor)

            Text(verbatim: showsFullURL ? parts.suffix : "")
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: true, vertical: false)
              .offset(y: addressOffset)
              .tabTapTarget(onActivate)
              .frame(width: wingWidth, alignment: .leading)
          }
          .font(Font(addressFont))
          .overlay {
            if hasTitle {
              Text(verbatim: title)
                .font(Font(titleFont))
                .frame(width: titleWidth)
                .offset(y: -10)
                .tabTapTarget(onActivate)
            }
          }
          .lineLimit(1)
          .foregroundStyle(.primary)
          .frame(height: geometry.size.height)
          .background {
            Color.clear
              .contentShape(Rectangle())
              .onTapGesture(perform: onDismiss)
          }
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.center)
        .scrollDisabled(!showsFullURL)
        .onChange(of: showsFullURL) { _, expanded in
          if !expanded { position.scrollTo(addressAnchor, anchor: .center) }
        }
      }
    }
  }

  private func textWidth(_ value: String, font: UIFont) -> CGFloat {
    ceil((value as NSString).size(withAttributes: [.font: font]).width)
  }
}

private extension View {
  func tabTapTarget(_ action: @escaping () -> Void) -> some View {
    frame(height: 44)
      .contentShape(Rectangle())
      .onTapGesture(perform: action)
  }
}
