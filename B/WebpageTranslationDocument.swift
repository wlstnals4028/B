import Foundation
import WebKit

/// Keeps translation bookkeeping outside the page's JavaScript world.
@MainActor
enum WebpageTranslationDocument {
  struct Fragment: Sendable {
    let id: String
    let text: String
  }

  struct Snapshot: Sendable {
    let token: String
    let fragments: [Fragment]
    let suggestedSourceLanguage: String?
    let sample: String
    let isTruncated: Bool
  }

  enum DocumentError: LocalizedError {
    case invalidResponse

    var errorDescription: String? { "페이지의 번역 정보를 읽지 못했습니다." }
  }

  private static let world = WKContentWorld.world(name: "B.WebpageTranslationDocument.v1")

  static func collect(in webView: WKWebView) async throws -> Snapshot {
    try Task.checkCancellation()
    let token = UUID().uuidString
    let result = try await webView.callAsyncJavaScript(helpers + collectScript,
      arguments: ["token": token], in: nil, contentWorld: world)
    try Task.checkCancellation()
    guard let result = result as? [String: Any], result["token"] as? String == token,
          let rows = result["fragments"] as? [[String: String]],
          let sample = result["sample"] as? String,
          let isTruncated = result["isTruncated"] as? Bool else { throw DocumentError.invalidResponse }
    let fragments = try rows.map { row in
      guard let id = row["id"], let text = row["text"] else { throw DocumentError.invalidResponse }
      return Fragment(id: id, text: text)
    }
    return Snapshot(token: token, fragments: fragments,
      suggestedSourceLanguage: result["suggestedSourceLanguage"] as? String,
      sample: sample, isTruncated: isTruncated)
  }

  /// A partial dictionary is supported; later batches retain earlier translations.
  static func apply(_ translations: [String: String], snapshot: Snapshot, in webView: WKWebView) async throws -> Int {
    try Task.checkCancellation()
    let result = try await webView.callAsyncJavaScript(helpers + applyScript,
      arguments: ["token": snapshot.token, "translations": translations], in: nil, contentWorld: world)
    return try count(from: result)
  }

  static func restore(in webView: WKWebView) async throws -> Int {
    let result = try await webView.callAsyncJavaScript(helpers + restoreScript,
      arguments: ["token": NSNull()], in: nil, contentWorld: world)
    return try count(from: result)
  }

  /// Restores only this job, so an old cancellation cannot undo a newer job.
  static func restore(snapshot: Snapshot, in webView: WKWebView) async throws -> Int {
    let result = try await webView.callAsyncJavaScript(helpers + restoreScript,
      arguments: ["token": snapshot.token], in: nil, contentWorld: world)
    return try count(from: result)
  }

  static func invalidate(snapshot: Snapshot, in webView: WKWebView) async throws {
    _ = try await webView.callAsyncJavaScript(helpers + invalidateScript,
      arguments: ["token": snapshot.token], in: nil, contentWorld: world)
  }

  private static func count(from result: Any?) throws -> Int {
    guard let number = result as? NSNumber else { throw DocumentError.invalidResponse }
    return number.intValue
  }

  private static let helpers = #"""
  const key = '__BWebpageTranslationDocumentV1';
  const maximumFragments = 5000;
  const maximumCharacters = 500000;
  const maximumFragmentLength = 2000;
  const excludedTags = new Set(['SCRIPT', 'STYLE', 'INPUT', 'TEXTAREA', 'SELECT', 'PRE', 'CODE', 'SVG', 'MATH', 'NOSCRIPT', 'TEMPLATE']);
  let state = globalThis[key];

  function assertDocument(expectedToken) {
    if (!state || state.document !== document || state.url !== document.URL ||
        (expectedToken != null && state.activeToken !== expectedToken)) {
      throw new Error('번역 작업 이후 페이지가 변경되었습니다. 다시 번역해 주세요.');
    }
  }

  function parentElementAcrossRoots(element) {
    if (element.parentElement) return element.parentElement;
    const root = element.getRootNode();
    if (root && root.host) return root.host;
    try { return element.ownerDocument.defaultView?.frameElement || null; }
    catch (_) { return null; }
  }

  function excluded(element) {
    if (excludedTags.has(element.tagName?.toUpperCase()) || element.hidden ||
        element.isContentEditable || element.getAttribute('translate')?.toLowerCase() === 'no' ||
        element.classList?.contains('notranslate') || element.getAttribute('aria-hidden') === 'true') return true;
    const view = element.ownerDocument.defaultView;
    if (!view) return true;
    const style = view.getComputedStyle(element);
    return style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' ||
      style.contentVisibility === 'hidden' || Number(style.opacity) === 0;
  }

  function eligible(node) {
    if (!node.isConnected || node.nodeType !== Node.TEXT_NODE) return false;
    const firstElement = node.parentElement || node.getRootNode()?.host;
    if (!firstElement) return false;
    for (let element = firstElement; element; element = parentElementAcrossRoots(element)) {
      if (excluded(element)) return false;
    }
    return true;
  }

  function scopeIsCurrent(entry) {
    return entry.node.isConnected && entry.node.ownerDocument === entry.document &&
      entry.document.URL === entry.url && documentIsAttached(entry.document);
  }

  function documentIsAttached(candidate) {
    for (let depth = 0; candidate && depth < 32; depth++) {
      if (candidate === document) return true;
      try {
        const frame = candidate.defaultView?.frameElement;
        if (!frame || !frame.isConnected || frame.contentDocument !== candidate) return false;
        candidate = frame.ownerDocument;
      } catch (_) { return false; }
    }
    return false;
  }

  function translatable(text) {
    const value = text.trim();
    if (!/\p{L}/u.test(value)) return false;
    if (/^(?:[a-z][a-z\d+.-]*:\/\/|mailto:|tel:|www\.)\S+$/i.test(value)) return false;
    if (/^(?:[\p{L}\p{N}-]+\.)+[\p{L}]{2,}(?::\d+)?(?:[/?#]\S*)?$/u.test(value)) return false;
    return true;
  }

  function partsFor(text) {
    const parts = [];
    let cursor = 0;
    while (cursor < text.length) {
      let end = Math.min(text.length, cursor + maximumFragmentLength);
      // Avoid separating a UTF-16 surrogate pair.
      if (end < text.length && /[\uD800-\uDBFF]/.test(text[end - 1])) end--;
      if (end < text.length) {
        const boundary = text.slice(cursor, end).search(/\s+\S*$/);
        if (boundary > maximumFragmentLength / 2) end = cursor + boundary + 1;
      }
      const chunk = text.slice(cursor, end);
      const match = chunk.match(/^(\s*)([\s\S]*?)(\s*)$/);
      parts.push({ prefix: match[1], original: match[2], suffix: match[3], translated: null, id: null });
      cursor = end;
    }
    return parts;
  }
  """#

  private static let collectScript = #"""
  if (!state || state.document !== document) {
    state = { document, url: document.URL, activeToken: null, originals: new WeakMap(), records: new Set(), originalCharacters: 0, entries: new Map() };
    globalThis[key] = state;
  }
  state.url = document.URL;
  state.activeToken = token;
  const entries = new Map();
  state.entries = entries;
  for (const record of state.records) {
    if (!record.node.isConnected || !documentIsAttached(record.document)) {
      state.records.delete(record);
      state.originalCharacters -= record.original.length;
      state.originals.delete(record.node);
    }
  }

  const fragments = [];
  const documents = new Set([document]);
  const eligibility = new WeakMap();
  const stack = [document.body || document.documentElement].filter(Boolean);
  let characters = 0;
  let scanned = 0;
  let shadowRoots = 0;
  let isTruncated = false;
  let sample = '';
  const started = performance.now();

  function visibleElement(element) {
    const ancestors = [];
    let allowed = true;
    for (; element; element = parentElementAcrossRoots(element)) {
      if (eligibility.has(element)) { allowed = eligibility.get(element); break; }
      ancestors.push(element);
      if (excluded(element)) { allowed = false; break; }
    }
    for (const ancestor of ancestors) eligibility.set(ancestor, allowed);
    return allowed;
  }

  while (stack.length) {
    assertDocument(token);
    if (++scanned > 50000 || performance.now() - started > 2500) { isTruncated = true; break; }
    const node = stack.pop();
    if (node.nodeType === Node.TEXT_NODE) {
      if (!node.isConnected || !visibleElement(node.parentElement || node.getRootNode()?.host)) continue;
      let record = state.originals.get(node);
      const current = node.data;
      const original = record && current === record.applied ? record.original : current;
      if (!translatable(original)) continue;
      if (original.length > maximumCharacters) { isTruncated = true; continue; }
      const parts = partsFor(original);
      const nonemptyParts = parts.filter(part => part.original.length > 0);
      const requestCharacters = nonemptyParts.reduce((sum, part) => sum + part.original.length, 0);
      if (fragments.length + nonemptyParts.length > maximumFragments || characters + requestCharacters > maximumCharacters) {
        isTruncated = true; break;
      }
      const priorLength = record?.original.length || 0;
      if (state.originalCharacters - priorLength + original.length > maximumCharacters) { isTruncated = true; continue; }
      if (!record) {
        record = { node, original, applied: null, document: node.ownerDocument, url: node.ownerDocument.URL };
        state.originals.set(node, record);
        state.records.add(record);
      } else {
        record.original = original;
        if (current !== record.applied) record.applied = null;
        record.document = node.ownerDocument;
        record.url = node.ownerDocument.URL;
      }
      state.originalCharacters += original.length - priorLength;
      const entry = { node, document: node.ownerDocument, url: node.ownerDocument.URL, expected: current, record, parts };
      for (const part of nonemptyParts) {
        part.id = 'fragment-' + fragments.length;
        fragments.push({ id: part.id, text: part.original });
        entries.set(part.id, { entry, part });
        if (sample.length < 4000) sample = (sample + (sample ? ' ' : '') + part.original).slice(0, 4000);
      }
      characters += requestCharacters;
    } else if (node.nodeType === Node.ELEMENT_NODE) {
      if (!visibleElement(node)) continue;
      for (let child = node.lastChild; child; child = child.previousSibling) {
        if (stack.length + scanned >= 50000) { isTruncated = true; break; }
        stack.push(child);
      }
      if (node.shadowRoot) {
        if (++shadowRoots <= 256) {
          for (let child = node.shadowRoot.lastChild; child; child = child.previousSibling) {
            if (stack.length + scanned >= 50000) { isTruncated = true; break; }
            stack.push(child);
          }
        } else isTruncated = true;
      }
      if (node.tagName === 'IFRAME') {
        try {
          const frameDocument = node.contentDocument;
          if (frameDocument && !documents.has(frameDocument)) {
            if (documents.size < 32) {
              documents.add(frameDocument);
              const root = frameDocument.body || frameDocument.documentElement;
              if (root) stack.push(root);
            } else isTruncated = true;
          }
        } catch (_) { /* Cross-origin frames are deliberately untouched. */ }
      }
    }
    if (scanned % 128 === 0) {
      await new Promise(resolve => setTimeout(resolve, 0));
      assertDocument(token);
    }
  }
  assertDocument(token);
  const language = document.documentElement?.getAttribute('lang')?.trim() || null;
  return { token, fragments, suggestedSourceLanguage: language, sample, isTruncated };
  """#

  private static let applyScript = #"""
  assertDocument(token);
  const changes = new Map();
  for (const [id, translation] of Object.entries(translations)) {
    const item = state.entries.get(id);
    if (!item || typeof translation !== 'string') throw new Error('번역 결과가 현재 페이지와 일치하지 않습니다.');
    const { entry, part } = item;
    // Live counters and ads must not prevent stable article text from translating.
    if (!scopeIsCurrent(entry) || entry.node.data !== entry.expected || !eligible(entry.node)) continue;
    if (!changes.has(entry)) changes.set(entry, new Map());
    changes.get(entry).set(part, translation.trim());
  }
  // Validate every affected node before making any DOM changes.
  assertDocument(token);
  let changed = 0;
  for (const [entry, replacements] of changes) {
    for (const [part, translated] of replacements) part.translated = translated;
    const text = entry.parts.map(part => part.prefix + (part.translated ?? part.original) + part.suffix).join('');
    if (entry.node.data !== text) { entry.node.data = text; changed++; }
    entry.expected = text;
    entry.record.applied = text;
  }
  return changed;
  """#

  private static let restoreScript = #"""
  if (!state) {
    if (token != null) throw new Error('원문을 복원할 번역 작업이 더 이상 유효하지 않습니다.');
    return 0;
  }
  assertDocument(token);
  state.activeToken = null;
  state.entries = new Map();
  let changed = 0;
  for (const record of state.records) {
    // The site's own edits take precedence over saved text.
    if (scopeIsCurrent(record) && record.applied != null && record.node.data === record.applied) {
      if (record.node.data !== record.original) { record.node.data = record.original; changed++; }
      record.applied = null;
    }
  }
  return changed;
  """#

  private static let invalidateScript = #"""
  if (state && state.document === document && state.activeToken === token) {
    state.activeToken = null;
    state.entries = new Map();
  }
  return null;
  """#
}
