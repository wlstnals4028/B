import SwiftUI
import Combine

/// Only the background observes this object, so blur updates don't rebuild rows.
@MainActor
final class TabPreviewMotion: ObservableObject {
  @Published private(set) var blurRadius: CGFloat = 32
  private var moving = false
  private var reduceMotion = false
  private var lastSample: (offset: CGFloat, time: TimeInterval)?
  private var lastMovement: (offset: CGFloat, time: TimeInterval)?
  private var filteredSpeed: CGFloat = 0
  private var slowWork: DispatchWorkItem?
  private var generation = 0
  private let now: () -> TimeInterval
  nonisolated private static let maximumScrollingBlur: CGFloat = 24
  private static let stationaryDelay: TimeInterval = 0.12

  init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    self.now = now
  }

  func reset(reduceMotion: Bool) {
    cancelWork()
    moving = false
    self.reduceMotion = reduceMotion
    lastSample = nil
    lastMovement = nil
    filteredSpeed = 0
    blurRadius = 32
  }

  func begin(at offset: CGFloat) {
    cancelWork()
    moving = true
    lastSample = (offset, now())
    lastMovement = (offset.rounded(), now())
    filteredSpeed = 0
    setBlur(0, duration: 0.22)
  }

  func sample(offset: CGFloat) {
    sample(offset: offset, isRelease: false)
  }

  private func sample(offset: CGFloat, isRelease: Bool) {
    guard moving else { return }
    let now = now()
    // Track every visible movement, even between throttled blur updates.
    // Match the scroll view's rounded offsets so a fractional release value
    // doesn't make a stationary finger look like a new movement.
    if lastMovement?.offset != offset.rounded() {
      lastMovement = (offset.rounded(), now)
    }
    guard let previous = lastSample else { lastSample = (offset, now); return }
    let elapsed = now - previous.time
    // At most 30 blur updates/second, even on a 120 Hz display.
    // Include a short final flick, but don't turn a duplicate release offset
    // into a zero-speed sample a fraction of a frame after the last movement.
    guard elapsed > 0, elapsed >= 1.0 / 30 || (isRelease && offset != previous.offset) else { return }
    lastSample = (offset, now)
    let speed = abs(offset - previous.offset) / elapsed
    if elapsed >= Self.stationaryDelay, offset == previous.offset {
      filteredSpeed = 0
    } else {
      filteredSpeed = filteredSpeed * 0.55 + min(speed, 3_000) * 0.45
    }
    let radius = Self.scrollingBlur(speed: filteredSpeed)
    if abs(radius - blurRadius) >= 0.5 { setBlur(radius, duration: 0.10) }
    scheduleStationaryBlur()
  }

  private func scheduleStationaryBlur() {
    slowWork?.cancel()
    guard let lastMovement else { return }
    let delay = max(0, Self.stationaryDelay - (now() - lastMovement.time))
    let generation = self.generation
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.moving, self.generation == generation, let lastMovement = self.lastMovement else { return }
      if self.now() - lastMovement.time < Self.stationaryDelay {
        self.scheduleStationaryBlur()
        return
      }
      self.filteredSpeed = 0
      self.slowWork = nil
      self.setBlur(0, duration: 0.18)
    }
    slowWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  func release(at offset: CGFloat, onCommit: () -> Void) {
    guard moving else { return }
    // Native alignment can change the release offset after a held pause.
    // Decide from the clear preview first, before sampling that movement.
    guard let lastMovement, now() - lastMovement.time >= Self.stationaryDelay,
          blurRadius == 0 else {
      sample(offset: offset, isRelease: true)
      return
    }
    cancelWork()
    moving = false
    lastSample = nil
    self.lastMovement = nil
    blurRadius = 0
    onCommit()
  }

  func cancel() {
    cancelWork()
    moving = false
    lastSample = nil
    lastMovement = nil
  }

  nonisolated static func scrollingBlur(speed: CGFloat) -> CGFloat {
    maximumScrollingBlur * min(max(speed, 0) / 1_800, 1)
  }

  private func setBlur(_ radius: CGFloat, duration: Double) {
    withAnimation(reduceMotion ? nil : .easeOut(duration: duration)) {
      blurRadius = radius
    }
  }

  private func cancelWork() {
    generation += 1
    slowWork?.cancel()
    slowWork = nil
  }
}
