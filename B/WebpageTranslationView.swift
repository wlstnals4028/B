import SwiftUI
import Translation
import WebKit

struct WebpageTranslationView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var browser: BrowserModel
  @ObservedObject private var translation: WebpageTranslationController
  @AppStorage("browser.translation.target") private var targetIdentifier = "ko"
  @State private var sourceIdentifier = ""
  @State private var languages: [Locale.Language] = []
  @State private var didLoadLanguages = false
  let onShowPage: () -> Void

  init(browser: BrowserModel, onShowPage: @escaping () -> Void) {
    self.browser = browser
    _translation = ObservedObject(wrappedValue: browser.translation)
    self.onShowPage = onShowPage
  }

  private var canTranslate: Bool {
    !browser.isStartPage && browser.navigationFailure == nil && !browser.isLoading
      && !browser.isClearingData && browser.webView.url != nil
      && ["http", "https"].contains(browser.currentURL.scheme?.lowercased() ?? "")
  }

  var body: some View {
    let configuration = translation.configuration
    return NavigationStack {
      Form {
        Section {
          Picker("원문 언어", selection: $sourceIdentifier) {
            Text("자동 감지").tag("")
            ForEach(languages, id: \.minimalIdentifier) { language in
              Text(languageName(language)).tag(language.minimalIdentifier)
            }
          }
          Picker("번역 언어", selection: $targetIdentifier) {
            ForEach(languages, id: \.minimalIdentifier) { language in
              Text(languageName(language)).tag(language.minimalIdentifier)
            }
          }
        } footer: {
          Text("필요한 언어는 Apple의 안내에 따라 다운로드합니다. 번역은 기기에서 처리됩니다.")
        }
        .disabled(translation.isWorking || languages.isEmpty)

        Section {
          if translation.isWorking {
            VStack(alignment: .leading, spacing: 12) {
              Text(translation.phaseTitle)
              if translation.phase == .translating {
                ProgressView(value: translation.progress)
              } else {
                ProgressView()
              }
            }
            .padding(.vertical, 4)
            Button("번역 중지", role: .cancel) { translation.cancel() }
          } else {
            Button(translation.translatedTargets[browser.selectedTabID] == nil ? "페이지 번역" : "페이지 다시 번역") {
              let source = languages.first { $0.minimalIdentifier == sourceIdentifier }
              let target = languages.first { $0.minimalIdentifier == targetIdentifier }
              guard let target else { return }
              translation.start(in: browser.webView, tabID: browser.selectedTabID, source: source, target: target)
            }
            .disabled(!canTranslate || languages.isEmpty)
            if translation.translatedTargets[browser.selectedTabID] != nil {
              Button("번역된 페이지 보기") {
                onShowPage()
                dismiss()
              }
              Button("원문 보기") {
                let view = browser.webView
                let id = browser.selectedTabID
                Task {
                  if await translation.restore(in: view, tabID: id) {
                    refreshPreview()
                    onShowPage()
                    dismiss()
                  }
                }
              }
              .disabled(!canTranslate)
            }
          }
          if let message = translation.message {
            Text(message)
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          if !canTranslate {
            Text("웹페이지 로딩이 끝난 뒤 번역할 수 있습니다.")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          if !didLoadLanguages {
            ProgressView("지원 언어를 확인하는 중입니다")
          } else if languages.isEmpty {
            Text("지원하는 번역 언어를 확인하지 못했습니다.")
              .foregroundStyle(.secondary)
            Button("지원 언어 다시 확인") { Task { await loadLanguages() } }
          }
        } footer: {
          Text("현재 페이지에 로드된 텍스트를 번역합니다. 입력 중인 내용과 코드는 유지되며, 새로 추가된 내용은 다시 번역할 수 있습니다.")
        }
      }
      .navigationTitle("웹사이트 번역")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("닫기") {
            translation.cancel()
            dismiss()
          }
        }
      }
    }
    .interactiveDismissDisabled(translation.isWorking)
    .onAppear { translation.resetPresentation() }
    .task { await loadLanguages() }
    .translationTask(configuration) { session in
      if await translation.translate(using: session, configurationVersion: configuration?.version) {
        refreshPreview()
        // Keep the sheet alive while the native language-download and
        // translation session run; close it only after DOM application ends.
        if !translation.isPartialTranslation {
          onShowPage()
          dismiss()
        }
      }
    }
  }

  private func loadLanguages() async {
    didLoadLanguages = false
    let available = await LanguageAvailability(preferredStrategy: .lowLatency).supportedLanguages
    guard !Task.isCancelled else { return }
    var seen = Set<String>()
    languages = available.filter { seen.insert($0.minimalIdentifier).inserted }
      .sorted { languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending }
    if !languages.contains(where: { $0.minimalIdentifier == targetIdentifier }), let first = languages.first {
      targetIdentifier = languages.first { $0.languageCode?.identifier == "ko" }?.minimalIdentifier ?? first.minimalIdentifier
    }
    didLoadLanguages = true
  }

  private func languageName(_ language: Locale.Language) -> String {
    Locale(identifier: "ko").localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
  }

  private func refreshPreview() {
    guard let tab = browser.tabs.first(where: { $0.id == browser.selectedTabID }) else { return }
    browser.previews.invalidate(tab.id, navigatingTo: browser.currentURL)
    browser.previews.capture(browser.webView, tab: tab)
  }
}
