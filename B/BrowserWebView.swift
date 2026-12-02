import UIKit
import WebKit

final class BrowserWebView: WKWebView {
  private var appliedTopInset: CGFloat = 0
  private var mediaSuspendedByBrowser = false

  func setBrowserMediaSuspended(_ suspended: Bool) {
    // WebKit counts suspension requests. Overlapping reasons share one request per web view.
    guard suspended != mediaSuspendedByBrowser else { return }
    mediaSuspendedByBrowser = suspended
    setAllMediaPlaybackSuspended(suspended, completionHandler: nil)
  }

  static func make(dataStore: WKWebsiteDataStore = .default()) -> BrowserWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    configuration.allowsInlineMediaPlayback = true
    ContentBlockerStore.shared.register(configuration.userContentController)
    configuration.userContentController.addUserScript(WKUserScript(
      source: inlineVideoScript,
      injectionTime: .atDocumentStart,
      forMainFrameOnly: false,
      in: .defaultClient
    ))
    return BrowserWebView(frame: .zero, configuration: configuration)
  }

  // iPhone video elements also need playsinline. Handle media-loading events
  // and the initial document, without polling or observing all DOM mutations.
  private static let inlineVideoScript = #"""
  (() => {
    function allowInline(video) {
      if (!(video instanceof HTMLVideoElement)) return;
      if (!video.hasAttribute('playsinline')) video.setAttribute('playsinline', '');
      if (!video.hasAttribute('webkit-playsinline')) video.setAttribute('webkit-playsinline', '');
    }
    function prepareVideos() {
      document.querySelectorAll('video').forEach(allowInline);
    }
    for (const event of ['loadstart', 'loadedmetadata', 'play']) {
      document.addEventListener(event, event => allowInline(event.target), true);
    }
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', prepareVideos, { once: true });
    } else {
      prepareVideos();
    }
  })();
  """#

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateTopInset()
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    updateTopInset()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    updateTopInset()
  }

  private func updateTopInset() {
    guard let window else { return }
    let nextInset = window.safeAreaInsets.top
    guard abs(nextInset - appliedTopInset) > 0.5 else { return }

    let wasAtTop = scrollView.contentOffset.y <= -appliedTopInset + 1
    appliedTopInset = nextInset

    // This padding belongs to the scrollable content. At the top it leaves
    // room for the status bar; scrolling naturally carries it offscreen.
    var inset = scrollView.contentInset
    inset.top = nextInset
    scrollView.contentInset = inset

    var indicatorInsets = scrollView.verticalScrollIndicatorInsets
    indicatorInsets.top = nextInset
    scrollView.verticalScrollIndicatorInsets = indicatorInsets

    // Preserve an existing reading position and an active pull-to-refresh.
    if wasAtTop, !scrollView.isDragging, !scrollView.isDecelerating,
       scrollView.refreshControl?.isRefreshing != true {
      scrollView.setContentOffset(
        CGPoint(x: scrollView.contentOffset.x, y: -nextInset), animated: false
      )
    }
  }
}
