import SwiftUI
import UIKit

struct BrowserDownloadPresentation: View {
  @ObservedObject var downloads: BrowserDownloadController
  let canPresent: Bool
  @State private var exportingFile: BrowserDownloadedFile?
  @State private var presentedFile: BrowserDownloadedFile?

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .sheet(item: $exportingFile, onDismiss: finishExport) { file in
        DownloadDocumentPicker(url: file.url)
      }
      .alert("다운로드 실패", isPresented: Binding(
        get: { canPresent && presentedFile == nil && downloads.errorMessage != nil },
        set: { if !$0 { downloads.errorMessage = nil } }
      )) {
        Button("확인", role: .cancel) { downloads.errorMessage = nil }
      } message: {
        Text(downloads.errorMessage ?? "")
      }
      .onAppear(perform: presentNextFile)
      .onChange(of: downloads.readyFiles.count) { _, _ in presentNextFile() }
      .onChange(of: downloads.errorMessage) { _, _ in presentNextFile() }
      .onChange(of: canPresent) { _, _ in presentNextFile() }
  }

  private func presentNextFile() {
    guard canPresent, presentedFile == nil, downloads.errorMessage == nil,
          let file = downloads.takeNextFile() else { return }
    presentedFile = file
    exportingFile = file
  }

  private func finishExport() {
    if let file = presentedFile { downloads.remove(file) }
    presentedFile = nil
    // Wait for the current system picker to finish dismissing before the next export.
    DispatchQueue.main.async { presentNextFile() }
  }
}

private struct DownloadDocumentPicker: UIViewControllerRepresentable {
  @Environment(\.dismiss) private var dismiss
  let url: URL

  func makeCoordinator() -> Coordinator { Coordinator(onDismiss: { dismiss() }) }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    picker.delegate = context.coordinator
    picker.shouldShowFileExtensions = true
    return picker
  }

  func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) { }

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    let onDismiss: () -> Void
    init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onDismiss() }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onDismiss() }
  }
}
