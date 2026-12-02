import SwiftUI
import UIKit

struct BrowserBottomMenu<Content: View>: View {
  let showsForward: Bool
  @ViewBuilder let content: (BrowserMenuAction) -> Content

  @AppStorage("browser.bottomActions.order.v1") private var storedOrder = ""
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @GestureState private var gestureActive = false
  @State private var dragging: BrowserMenuAction?
  @State private var dragLocation = CGPoint.zero
  @State private var grabOffset: CGSize?
  @State private var frames: [BrowserMenuAction: CGRect] = [:]
  @State private var haptics: UISelectionFeedbackGenerator?

  private let coordinateSpace = "browserBottomMenu"

  private var visibleActions: [BrowserMenuAction] {
    BrowserMenuAction.ordered(from: storedOrder).filter { showsForward || $0 != .forward }
  }

  var body: some View {
    BrowserMenuLayout() {
      // One stable ForEach keeps the drag alive when an item crosses rows.
      ForEach(visibleActions) { action in
        ZStack {
          content(action)
            .disabled(dragging != nil)
            .accessibilityIdentifier(action == .keepAlive ? "keepAliveButton" : "menuAction.\(action.rawValue)")
            .accessibilityHint("길게 누른 뒤 끌어서 메뉴 순서 변경")
            .accessibilityAction(named: Text("메뉴 앞쪽으로 이동")) { move(action, by: -1) }
            .accessibilityAction(named: Text("메뉴 뒤쪽으로 이동")) { move(action, by: 1) }
        }
        .frame(width: BrowserMenuLayout.itemWidth, height: BrowserMenuLayout.itemHeight)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(coordinateSpace)) } action: { frames[action] = $0 }
        .opacity(dragging == action ? 0.2 : 1)
        .simultaneousGesture(reorderGesture(for: action))
      }
    }
    .frame(maxWidth: .infinity)
    .coordinateSpace(name: coordinateSpace)
    .overlay(alignment: .topLeading) {
      if let dragging {
        content(dragging)
          .frame(width: BrowserMenuLayout.itemWidth, height: BrowserMenuLayout.itemHeight)
          .scaleEffect(1.12)
          .position(dragLocation)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .onChange(of: gestureActive) { _, active in
      if !active { finishDrag() }
    }
    .onChange(of: showsForward) { _, _ in
      finishDrag()
      frames = frames.filter { visibleActions.contains($0.key) }
    }
    .onDisappear { finishDrag() }
  }

  private func reorderGesture(for action: BrowserMenuAction) -> some Gesture {
    LongPressGesture(minimumDuration: 0.35, maximumDistance: 12)
      .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpace)))
      .updating($gestureActive) { value, active, _ in
        if case .second(true, _) = value { active = true }
      }
      .onChanged { value in
        guard case .second(true, let drag) = value else { return }
        if dragging == nil {
          guard let frame = frames[action] else { return }
          dragging = action
          dragLocation = CGPoint(x: frame.midX, y: frame.midY)
          haptics = UISelectionFeedbackGenerator()
          haptics?.selectionChanged()
          haptics?.prepare()
        }
        guard let drag else { return }
        if grabOffset == nil, let frame = frames[action] {
          grabOffset = CGSize(width: frame.midX - drag.startLocation.x, height: frame.midY - drag.startLocation.y)
        }
        let offset = grabOffset ?? .zero
        dragLocation = CGPoint(x: drag.location.x + offset.width, y: drag.location.y + offset.height)
        move(action, to: drag.location)
      }
      .onEnded { _ in finishDrag() }
  }

  private func move(_ action: BrowserMenuAction, to location: CGPoint) {
    let visibleFrames = frames.filter { visibleActions.contains($0.key) }
    let bounds = visibleFrames.values.reduce(CGRect.null) { $0.union($1) }
    guard bounds.insetBy(dx: -2, dy: -2).contains(location),
          let target = visibleActions.min(by: {
            distance(from: location, to: visibleFrames[$0]) < distance(from: location, to: visibleFrames[$1])
          }), target != action else { return }
    reorder(action, to: target)
  }

  private func distance(from point: CGPoint, to frame: CGRect?) -> CGFloat {
    guard let frame else { return .greatestFiniteMagnitude }
    return pow(point.x - frame.midX, 2) + pow(point.y - frame.midY, 2)
  }

  private func move(_ action: BrowserMenuAction, by offset: Int) {
    guard let source = visibleActions.firstIndex(of: action) else { return }
    let target = source + offset
    guard visibleActions.indices.contains(target) else { return }
    reorder(action, to: visibleActions[target])
  }

  private func reorder(_ action: BrowserMenuAction, to target: BrowserMenuAction) {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
      storedOrder = BrowserMenuAction.moving(action, to: target, in: storedOrder)
    }
    haptics?.selectionChanged()
    haptics?.prepare()
  }

  private func finishDrag() {
    dragging = nil
    grabOffset = nil
    haptics = nil
  }
}

struct BrowserMenuLayout: Layout {
  static let itemWidth: CGFloat = 52
  static let itemHeight: CGFloat = 64
  static let spacing: CGFloat = 4

  private func columns(count: Int, width: CGFloat) -> Int {
    let available = max(1, Int((width + Self.spacing) / (Self.itemWidth + Self.spacing)))
    return count <= available ? max(1, count) : min(6, available)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard !subviews.isEmpty else { return .zero }
    let idealWidth = CGFloat(min(6, subviews.count)) * (Self.itemWidth + Self.spacing) - Self.spacing
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
    let columns = columns(count: subviews.count, width: width)
    let rows = (subviews.count + columns - 1) / columns
    return CGSize(width: width, height: CGFloat(rows) * (Self.itemHeight + Self.spacing) - Self.spacing)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let columns = columns(count: subviews.count, width: bounds.width)
    for index in subviews.indices {
      let row = index / columns
      let column = index % columns
      let count = min(columns, subviews.count - row * columns)
      let width = CGFloat(count) * (Self.itemWidth + Self.spacing) - Self.spacing
      subviews[index].place(
        at: CGPoint(x: bounds.midX - width / 2 + CGFloat(column) * (Self.itemWidth + Self.spacing),
                    y: bounds.minY + CGFloat(row) * (Self.itemHeight + Self.spacing)),
        anchor: .topLeading,
        proposal: ProposedViewSize(width: Self.itemWidth, height: Self.itemHeight)
      )
    }
  }
}
