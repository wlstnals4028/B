import SwiftUI
import UIKit

struct TabGroupSwitcher: View {
  let groups: [BrowserTabGroup]
  let selectedID: UUID
  let onPreview: (UUID) -> Void
  let onSelect: (UUID) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var centeredID: UUID?
  @State private var touched = false
  @State private var haptics: UISelectionFeedbackGenerator?
  @State private var snapRequest: SnapRequest?

  private struct SnapRequest: Equatable {
    let id: UUID
    let token = UUID()
  }

  var body: some View {
    GeometryReader { geometry in
      let layout = GroupLayout(groups: groups, viewportWidth: geometry.size.width)
      ScrollViewReader { position in
        ScrollView(.horizontal) {
          HStack(spacing: GroupLayout.spacing) {
            ForEach(layout.items) { item in
              let group = item.group
              Button { snap(to: group.id) } label: {
                Text(group.name)
                  .font(.system(size: GroupLayout.fontSize))
                  .lineLimit(1)
                  .fixedSize(horizontal: true, vertical: false)
              }
              .buttonStyle(.plain)
              .foregroundStyle(group.id == (touched ? centeredID : selectedID) ? .primary : .secondary)
              .accessibilityAddTraits(group.id == selectedID ? .isSelected : [])
              .frame(width: item.width, height: 88)
              .id(group.id)
            }
          }
          .scrollTargetLayout()
          .padding(.leading, layout.leadingPadding)
          .padding(.trailing, layout.trailingPadding)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: UUID?.self) { scroll in
          layout.closestID(to: scroll.contentOffset.x + scroll.containerSize.width / 2)
        } action: { _, id in
          if touched, let previousID = centeredID, let id, previousID != id {
            haptics?.selectionChanged()
            haptics?.prepare()
          }
          centeredID = id
          if touched, let id { onPreview(id) }
        }
        .onScrollPhaseChange { oldPhase, phase, context in
          if phase == .tracking || phase == .interacting {
            if haptics == nil { haptics = UISelectionFeedbackGenerator() }
            haptics?.prepare()
          }
          if phase == .interacting {
            snapRequest = nil
            touched = true
            if let id = centeredID { onPreview(id) }
          }
          if oldPhase == .interacting, phase == .decelerating || phase == .idle {
            // Use the finger-release position, not the distant inertial destination.
            let center = context.geometry.contentOffset.x + context.geometry.containerSize.width / 2
            if let id = layout.closestID(to: center) { snap(to: id) }
          }
        }
        .onChange(of: snapRequest) { _, request in
          guard let request else { return }
          // Replaces native deceleration with one short, animated snap. Keeping
          // this request separate also prevents model updates from jumping the scroll.
          let animation: Animation = reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.26, bounce: 0.08)
          withAnimation(animation, completionCriteria: .removed) {
            position.scrollTo(request.id, anchor: .center)
          } completion: {
            if snapRequest == request { snapRequest = nil }
          }
        }
        .onAppear {
          centeredID = selectedID
          position.scrollTo(selectedID, anchor: .center)
        }
        .onChange(of: selectedID) { _, id in
          guard !touched, snapRequest == nil else { return }
          snapRequest = SnapRequest(id: id)
        }
        // Selection bookkeeping changes groups too; only structural changes
        // should recenter the scroller while a finger is moving.
        .onChange(of: groups.map(\.id)) { _, _ in position.scrollTo(selectedID, anchor: .center) }
        .onChange(of: groups.map(\.name)) { _, _ in position.scrollTo(selectedID, anchor: .center) }
        .onChange(of: geometry.size.width) { _, _ in position.scrollTo(selectedID, anchor: .center) }
      }
    }
    .frame(height: 88)
    .accessibilityLabel("탭 그룹")
  }

  private func snap(to id: UUID) {
    touched = false
    centeredID = id
    snapRequest = SnapRequest(id: id)
    onSelect(id)
  }
}

private struct GroupLayout {
  static let fontSize: CGFloat = 50
  static let spacing: CGFloat = 24

  struct Item: Identifiable {
    let group: BrowserTabGroup
    let width: CGFloat
    let center: CGFloat
    var id: UUID { group.id }
  }

  let items: [Item]
  let leadingPadding: CGFloat
  let trailingPadding: CGFloat

  init(groups: [BrowserTabGroup], viewportWidth: CGFloat) {
    let minimumWidth = max(0, (viewportWidth - Self.spacing) / 2)
    let font = UIFont.systemFont(ofSize: Self.fontSize)
    let widths = groups.map { group in
      max(minimumWidth, ceil((group.name as NSString).size(withAttributes: [.font: font]).width))
    }
    let leading = max(0, (viewportWidth - (widths.first ?? viewportWidth)) / 2)
    leadingPadding = leading
    trailingPadding = max(0, (viewportWidth - (widths.last ?? viewportWidth)) / 2)
    var x = leading
    items = zip(groups, widths).map { group, width in
      let item = Item(group: group, width: width, center: x + width / 2)
      x += width + Self.spacing
      return item
    }
  }

  // Names have different widths, so find the nearest actual center instead of dividing by a fixed stride.
  func closestID(to center: CGFloat) -> UUID? {
    items.min { abs($0.center - center) < abs($1.center - center) }?.id
  }
}
