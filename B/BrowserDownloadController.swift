import Combine
import Foundation
import WebKit

nonisolated enum BrowserDownloadPolicy {
  static func shouldDownload(_ response: URLResponse, canShowMIMEType: Bool) -> Bool {
    if let http = response as? HTTPURLResponse {
      guard (200...299).contains(http.statusCode) else { return false }
      let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?
        .split(separator: ";", maxSplits: 1).first?
        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if disposition == "attachment" { return true }
    }
    return !canShowMIMEType
  }

  static func filename(_ suggested: String) -> String {
    let component = (suggested.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
    let cleaned = String(component.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return "download" }
    let pathExtension = (cleaned as NSString).pathExtension
    let suffix = pathExtension.isEmpty || pathExtension.utf8.count > 32 ? "" : "." + pathExtension
    var stem = suffix.isEmpty ? cleaned : (cleaned as NSString).deletingPathExtension
    while stem.utf8.count + suffix.utf8.count > 200 { stem.removeLast() }
    return (stem.isEmpty ? "download" : stem) + suffix
  }
}

struct BrowserDownloadedFile: Identifiable {
  let id = UUID()
  let url: URL
  let directory: URL
  let groupID: UUID
}

@MainActor
final class BrowserDownloadController: NSObject, ObservableObject, WKDownloadDelegate {
  @Published private(set) var readyFiles: [BrowserDownloadedFile] = []
  @Published var errorMessage: String?

  private struct Transfer {
    let download: WKDownload
    let groupID: UUID
    var directory: URL?
    var destination: URL?
  }
  private var transfers: [ObjectIdentifier: Transfer] = [:]

  func start(_ download: WKDownload, groupID: UUID) {
    transfers[ObjectIdentifier(download)] = Transfer(download: download, groupID: groupID)
    download.delegate = self
  }

  func takeNextFile() -> BrowserDownloadedFile? {
    guard !readyFiles.isEmpty else { return nil }
    return readyFiles.removeFirst()
  }

  func remove(_ file: BrowserDownloadedFile) {
    try? FileManager.default.removeItem(at: file.directory)
  }

  func cancel(groupID: UUID) {
    for (id, transfer) in Array(transfers) where transfer.groupID == groupID {
      transfers.removeValue(forKey: id)
      transfer.download.delegate = nil
      transfer.download.cancel { _ in
        if let directory = transfer.directory { try? FileManager.default.removeItem(at: directory) }
      }
    }
    let removed = readyFiles.filter { $0.groupID == groupID }
    readyFiles.removeAll { $0.groupID == groupID }
    for file in removed { remove(file) }
  }

  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
    let id = ObjectIdentifier(download)
    guard var transfer = transfers[id] else { completionHandler(nil); return }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("BrowserDownloads", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let destination = directory.appendingPathComponent(BrowserDownloadPolicy.filename(suggestedFilename))
      transfer.directory = directory
      transfer.destination = destination
      transfers[id] = transfer
      completionHandler(destination)
    } catch {
      transfers.removeValue(forKey: id)
      try? FileManager.default.removeItem(at: directory)
      errorMessage = "파일을 저장할 공간을 준비하지 못했습니다. \(error.localizedDescription)"
      completionHandler(nil)
    }
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let transfer = transfers.removeValue(forKey: ObjectIdentifier(download)),
          let destination = transfer.destination, let directory = transfer.directory else { return }
    readyFiles.append(BrowserDownloadedFile(url: destination, directory: directory, groupID: transfer.groupID))
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    guard let transfer = transfers.removeValue(forKey: ObjectIdentifier(download)) else { return }
    if let directory = transfer.directory { try? FileManager.default.removeItem(at: directory) }
    let error = error as NSError
    if error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled {
      errorMessage = "다운로드하지 못했습니다. \(error.localizedDescription)"
    }
  }

  func download(_ download: WKDownload, didReceive challenge: URLAuthenticationChallenge,
                completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    completionHandler(.performDefaultHandling, nil)
  }
}
