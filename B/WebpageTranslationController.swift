import Combine
import Foundation
import NaturalLanguage
import Translation
import WebKit

@MainActor
final class WebpageTranslationController: ObservableObject {
  enum Phase: Equatable {
    case idle, collecting, preparing, translating, applying, restoring, finished
  }

  @Published private(set) var configuration: TranslationSession.Configuration?
  @Published private(set) var phase: Phase = .idle
  @Published private(set) var progress: Double = 0
  @Published private(set) var message: String?
  @Published private(set) var translatedTargets: [UUID: String] = [:]
  @Published private(set) var isPartialTranslation = false

  var isWorking: Bool {
    switch phase {
    case .collecting, .preparing, .translating, .applying, .restoring: true
    case .idle, .finished: false
    }
  }

  var phaseTitle: String {
    switch phase {
    case .collecting: "페이지의 텍스트를 읽는 중입니다"
    case .preparing: "번역 언어를 준비하는 중입니다"
    case .translating: "페이지를 번역하는 중입니다"
    case .applying: "번역을 페이지에 반영하는 중입니다"
    case .restoring: "원문으로 되돌리는 중입니다"
    case .idle, .finished: "웹사이트 번역"
    }
  }

  private final class Job {
    let id = UUID()
    let tabID: UUID
    weak var view: WKWebView?
    let target: Locale.Language
    var source: Locale.Language?
    var snapshot: WebpageTranslationDocument.Snapshot?
    var configurationVersion: Int?
    var isCleaningUp = false

    init(tabID: UUID, view: WKWebView, source: Locale.Language?, target: Locale.Language) {
      self.tabID = tabID
      self.view = view
      self.source = source
      self.target = target
    }
  }

  private enum Failure: LocalizedError {
    case emptyPage, unsupportedPair, sameLanguage, invalidResponse

    var errorDescription: String? {
      switch self {
      case .emptyPage: "번역할 텍스트가 없습니다. 이미지나 PDF 안의 글자는 번역할 수 없습니다."
      case .unsupportedPair: "Apple 번역에서 지원하지 않는 언어 조합입니다. 원문 언어와 번역 언어를 확인해 주세요."
      case .sameLanguage: "페이지가 이미 선택한 언어로 되어 있습니다. 다른 원문 언어 또는 번역 언어를 선택해 주세요."
      case .invalidResponse: "번역 결과를 모두 받지 못했습니다. 다시 시도해 주세요."
      }
    }
  }

  private var job: Job?
  private var collectionTask: Task<Void, Never>?
  private var activeSession: TranslationSession?
  private var lastConfiguration: TranslationSession.Configuration?

  func resetPresentation() {
    guard !isWorking else { return }
    phase = .idle
    message = nil
    progress = 0
    isPartialTranslation = false
  }

  func start(in view: WKWebView, tabID: UUID, source: Locale.Language?, target: Locale.Language) {
    guard !isWorking, !view.isLoading else { return }
    let next = Job(tabID: tabID, view: view, source: source, target: target)
    job = next
    phase = .collecting
    message = nil
    progress = 0
    isPartialTranslation = false
    collectionTask = Task { [weak self] in
      guard let self else { return }
      do {
        let snapshot = try await WebpageTranslationDocument.collect(in: view)
        next.snapshot = snapshot
        try self.checkCurrent(next)
        guard !snapshot.fragments.isEmpty else { throw Failure.emptyPage }
        let availability = LanguageAvailability(preferredStrategy: .lowLatency)
        if next.source == nil {
          let languages = await availability.supportedLanguages
          try self.checkCurrent(next)
          next.source = self.detectSource(in: snapshot, supported: languages)
        }
        if let source = next.source, source.isEquivalent(to: target) { throw Failure.sameLanguage }
        let status: LanguageAvailability.Status
        if let source = next.source {
          status = await availability.status(from: source, to: target)
        } else {
          status = try await availability.status(for: snapshot.sample, to: target)
        }
        try self.checkCurrent(next)
        guard status != .unsupported else { throw Failure.unsupportedPair }
        self.phase = .preparing
        var requested = self.lastConfiguration ?? TranslationSession.Configuration(preferredStrategy: .lowLatency)
        requested.source = next.source
        requested.target = target
        requested.invalidate()
        next.configurationVersion = requested.version
        self.lastConfiguration = requested
        self.configuration = requested
      } catch {
        await self.finishWithError(error, job: next)
      }
    }
  }

  // The session belongs to the visible translation sheet and is retained only
  // for the duration of this run, so navigation can cancel its current work.
  func translate(using session: TranslationSession, configurationVersion: Int?) async -> Bool {
    guard !Task.isCancelled, let current = job,
          let configurationVersion, current.configurationVersion == configurationVersion,
          let view = current.view, let snapshot = current.snapshot else { return false }
    activeSession = session
    defer {
      if job?.id == current.id { activeSession = nil }
    }
    do {
      try checkCurrent(current)
      if current.source != nil { try await session.prepareTranslation() }
      try checkCurrent(current)
      phase = .translating

      // Repeated navigation labels share one request. Responses carry IDs,
      // because Apple may return a batch's translations out of order.
      var fragmentsByText: [String: [String]] = [:]
      var texts: [String] = []
      for fragment in snapshot.fragments {
        if fragmentsByText[fragment.text] == nil { texts.append(fragment.text) }
        fragmentsByText[fragment.text, default: []].append(fragment.id)
      }
      var translated: [String: String] = [:]
      var cursor = 0
      var completed = 0
      while cursor < texts.count {
        try checkCurrent(current)
        var batch: [TranslationSession.Request] = []
        var characters = 0
        while cursor < texts.count, batch.count < 32 {
          let text = texts[cursor]
          if !batch.isEmpty, characters + text.utf16.count > 12_000 { break }
          batch.append(.init(sourceText: text, clientIdentifier: String(cursor)))
          characters += text.utf16.count
          cursor += 1
        }
        var received = Set<String>()
        let expected = Set(batch.compactMap(\.clientIdentifier))
        for try await response in session.translate(batch: batch) {
          try checkCurrent(current)
          guard let id = response.clientIdentifier, expected.contains(id),
                let index = Int(id), texts.indices.contains(index),
                !response.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                received.insert(id).inserted else { throw Failure.invalidResponse }
          for fragmentID in fragmentsByText[texts[index]] ?? [] { translated[fragmentID] = response.targetText }
          completed += 1
          progress = Double(completed) / Double(texts.count)
        }
        guard received == expected else { throw Failure.invalidResponse }
      }
      try checkCurrent(current)
      phase = .applying
      let changed = try await WebpageTranslationDocument.apply(translated, snapshot: snapshot, in: view)
      try checkCurrent(current)
      guard changed > 0 else { throw Failure.emptyPage }
      translatedTargets[current.tabID] = current.target.minimalIdentifier
      isPartialTranslation = snapshot.isTruncated
      message = snapshot.isTruncated
        ? "페이지가 길어 일부 텍스트를 번역했습니다. 원문 보기로 되돌릴 수 있습니다."
        : "페이지를 번역했습니다. 새로 추가된 내용은 메뉴에서 다시 번역할 수 있습니다."
      phase = .finished
      progress = 1
      activeSession = nil
      job = nil
      collectionTask = nil
      return true
    } catch {
      await finishWithError(error, job: current)
      return false
    }
  }

  func restore(in view: WKWebView, tabID: UUID) async -> Bool {
    guard !isWorking else { return false }
    let current = Job(tabID: tabID, view: view, source: nil,
                      target: Locale.Language(identifier: translatedTargets[tabID] ?? "ko"))
    job = current
    phase = .restoring
    message = nil
    do {
      _ = try await WebpageTranslationDocument.restore(in: view)
      try checkCurrent(current)
      translatedTargets.removeValue(forKey: tabID)
      job = nil
      phase = .finished
      message = "원문으로 되돌렸습니다."
      return true
    } catch {
      guard job?.id == current.id else { return false }
      job = nil
      phase = .idle
      message = "페이지가 바뀌어 원문을 복원하지 못했습니다. 페이지를 새로고침해 주세요."
      return false
    }
  }

  func cancel() {
    guard let current = job else {
      configuration = nil
      return
    }
    if current.isCleaningUp {
      // Error cleanup already owns this token. Do not race its invalidate or
      // restore with a second rollback when the sheet is closed.
      activeSession?.cancel()
      configuration = nil
      return
    }
    job = nil
    collectionTask?.cancel()
    collectionTask = nil
    activeSession?.cancel()
    activeSession = nil
    configuration = nil
    phase = .idle
    progress = 0
    message = "번역을 중지했습니다."
    // A single guarded restore either rolls back a just-applied result or
    // invalidates the token before it can be applied. A newer job is untouched.
    if let view = current.view, let snapshot = current.snapshot {
      translatedTargets.removeValue(forKey: current.tabID)
      Task { _ = try? await WebpageTranslationDocument.restore(snapshot: snapshot, in: view) }
    }
  }

  func invalidate(tabID: UUID) {
    if job?.tabID == tabID { cancel() }
    translatedTargets.removeValue(forKey: tabID)
  }

  private func checkCurrent(_ current: Job) throws {
    try Task.checkCancellation()
    guard job?.id == current.id, current.view != nil else { throw CancellationError() }
  }

  private func finishWithError(_ error: Error, job current: Job) async {
    // cancel() owns rollback for a cancelled job. An old task must not
    // invalidate the token before that rollback (or a newer run) can finish.
    guard job?.id == current.id else { return }
    current.isCleaningUp = true
    if let view = current.view, let snapshot = current.snapshot {
      if phase == .applying {
        _ = try? await WebpageTranslationDocument.restore(snapshot: snapshot, in: view)
        if job?.id == current.id { translatedTargets.removeValue(forKey: current.tabID) }
      } else {
        try? await WebpageTranslationDocument.invalidate(snapshot: snapshot, in: view)
      }
    }
    guard job?.id == current.id else { return }
    activeSession?.cancel()
    activeSession = nil
    job = nil
    collectionTask = nil
    phase = .idle
    progress = 0
    switch error {
    case is CancellationError, TranslationError.alreadyCancelled:
      message = "번역을 중지했습니다."
    case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
         TranslationError.unsupportedLanguagePairing:
      message = Failure.unsupportedPair.localizedDescription
    case TranslationError.unableToIdentifyLanguage:
      message = "원문 언어를 감지하지 못했습니다. 원문 언어를 직접 선택해 주세요."
    case TranslationError.notInstalled:
      message = "번역 언어를 준비하지 못했습니다. 인터넷 연결을 확인하고 언어 다운로드를 다시 시도해 주세요."
    case TranslationError.nothingToTranslate:
      message = Failure.emptyPage.localizedDescription
    case let failure as Failure:
      message = failure.localizedDescription
    default:
      message = "번역하지 못했습니다. 페이지와 언어 다운로드 상태를 확인한 뒤 다시 시도해 주세요."
    }
  }

  private func detectSource(in snapshot: WebpageTranslationDocument.Snapshot,
                            supported languages: [Locale.Language]) -> Locale.Language? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(snapshot.sample)
    let candidates = [recognizer.dominantLanguage?.rawValue, snapshot.suggestedSourceLanguage].compactMap { $0 }
    for identifier in candidates {
      let language = Locale.Language(identifier: identifier)
      if let exact = languages.first(where: { $0.isEquivalent(to: language) }) { return exact }
      if let match = languages.first(where: {
        $0.languageCode == language.languageCode && (language.script == nil || $0.script == language.script)
      }) { return match }
    }
    return nil
  }
}
