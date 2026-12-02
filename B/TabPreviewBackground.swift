import SwiftUI

struct TabPreviewBackground: View {
  @ObservedObject var previews: TabPreviewStore
  @ObservedObject var motion: TabPreviewMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  let tab: BrowserTab?

  var body: some View {
    GeometryReader { geometry in
      ZStack {
        Color(uiColor: .systemBackground)
        if !reduceTransparency {
          if let image = previews.image {
            Image(uiImage: image)
              .resizable()
              .scaledToFill()
              .frame(width: geometry.size.width, height: geometry.size.height)
              .clipped()
              .blur(radius: motion.blurRadius, opaque: true)
          } else if let tab {
            // Evicted/unvisited tabs have no screenshot. Don't show the wrong
            // page or wake a web process just to make a preview.
            VStack(spacing: 14) {
              Image(systemName: "globe").font(.system(size: 40, weight: .light))
              Text(tab.displayTitle).font(.title3).lineLimit(1)
              Text(tab.isStartPage ? "즐겨찾기를 표시합니다" : "열면 페이지가 표시됩니다").font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, geometry.size.height * 0.18)
            .blur(radius: min(motion.blurRadius / 8, 3))
          }
          Color(uiColor: .systemBackground)
            .opacity(0.08 + Double(motion.blurRadius / 32) * 0.26)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .clipped()
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
