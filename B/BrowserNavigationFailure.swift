import Foundation

struct BrowserNavigationFailure: Equatable {
  let url: URL
  let title: String
  let message: String

  init(error: NSError, url: URL) {
    self.url = url
    guard error.domain == NSURLErrorDomain else {
      title = "페이지를 열지 못했습니다"
      message = "잠시 후 다시 시도하거나 주소를 확인해 주세요."
      return
    }
    switch error.code {
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
      title = "인터넷 연결을 확인해 주세요"
      message = "네트워크 연결이 끊겼습니다. 연결한 뒤 다시 시도해 주세요."
    case NSURLErrorTimedOut:
      title = "응답 시간이 너무 오래 걸립니다"
      message = "사이트가 제때 응답하지 않았습니다. 잠시 후 다시 시도해 주세요."
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost:
      title = "사이트에 연결할 수 없습니다"
      message = "주소가 올바른지 확인하거나 잠시 후 다시 시도해 주세요."
    case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
         NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
         NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
         NSURLErrorClientCertificateRequired:
      title = "안전하게 연결할 수 없습니다"
      message = "사이트의 인증서 또는 보안 연결에 문제가 있습니다. 기기의 날짜와 주소를 확인해 주세요."
    case NSURLErrorAppTransportSecurityRequiresSecureConnection:
      title = "보안 연결이 필요합니다"
      message = "이 주소는 기기의 보안 정책에 따라 열 수 없습니다. HTTPS 주소가 있는지 확인해 주세요."
    case NSURLErrorUnsupportedURL, NSURLErrorBadURL:
      title = "이 주소를 열 수 없습니다"
      message = "지원하는 웹 주소인지 확인해 주세요."
    default:
      title = "페이지를 열지 못했습니다"
      message = "잠시 후 다시 시도하거나 주소를 확인해 주세요."
    }
  }

  private init(url: URL, title: String, message: String) {
    self.url = url
    self.title = title
    self.message = message
  }

  static func processTerminated(url: URL) -> BrowserNavigationFailure {
    BrowserNavigationFailure(url: url, title: "페이지가 반복해서 종료되었습니다",
      message: "자동 새로고침을 멈췄습니다. 다시 시도하거나 다른 주소를 열어 주세요.")
  }
}
