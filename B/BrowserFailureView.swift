import SwiftUI

struct BrowserFailureView: View {
  let failure: BrowserNavigationFailure
  let onRetry: () -> Void
  let onEditAddress: () -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Image(systemName: "exclamationmark.circle")
          .font(.system(size: 42, weight: .light))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Text(failure.title)
          .font(.title2.weight(.semibold))
        Text(failure.message)
          .font(.body)
          .foregroundStyle(.secondary)
        Text(failure.url.browserDisplayAddress)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
        HStack(spacing: 16) {
          Button("다시 시도", action: onRetry)
            .buttonStyle(.borderedProminent)
          Button("주소 수정", action: onEditAddress)
            .buttonStyle(.bordered)
        }
        .padding(.top, 4)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: 480)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 28)
      .padding(.vertical, 60)
    }
    .defaultScrollAnchor(.center)
  }
}
