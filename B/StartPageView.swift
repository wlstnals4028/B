import SwiftUI

struct StartPageView: View {
  var groupName: String? = nil
  var isSearchEnabled = true
  @ObservedObject var favorites: FavoritesStore
  var onOpen: (URL) -> Void
  @State private var editor: FavoriteEditorRequest?
  @State private var searchText = ""
  @FocusState private var isSearchFocused: Bool

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        HStack(alignment: .center) {
          VStack(alignment: .leading, spacing: 6) {
            if let groupName {
              Text(groupName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            Text("즐겨찾기")
              .font(.largeTitle.weight(.semibold))
          }
          Spacer()
          Button {
            editor = FavoriteEditorRequest()
          } label: {
            Image(systemName: "plus")
              .font(.title3.weight(.medium))
              .frame(width: 44, height: 44)
              .background(Color(uiColor: .secondarySystemBackground), in: Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("즐겨찾기 추가")
        }

        if favorites.favorites.isEmpty {
          emptyState
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 16)], alignment: .leading, spacing: 28) {
            ForEach(favorites.favorites) { favorite in
              favoriteTile(favorite)
            }
          }
        }
      }
      .frame(maxWidth: 560, alignment: .leading)
      .padding(.horizontal, 28)
      .padding(.top, 40)
      .padding(.bottom, 32)
      .frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Color(uiColor: .systemBackground))
    .safeAreaInset(edge: .bottom, spacing: 0) {
      searchBar
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
    .onChange(of: isSearchEnabled) { _, enabled in
      if !enabled { isSearchFocused = false }
    }
    .onDisappear { isSearchFocused = false }
    .sheet(item: $editor) { request in
      FavoriteEditor(favorite: request.favorite, favorites: favorites)
    }
  }

  private var canSubmitSearch: Bool {
    !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var searchBar: some View {
    HStack(spacing: 12) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("검색어 또는 웹 주소", text: $searchText)
        .textFieldStyle(.plain)
        .keyboardType(.webSearch)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.go)
        .focused($isSearchFocused)
        .onSubmit(openSearch)
        .accessibilityLabel("검색어 또는 웹 주소")
        .accessibilityIdentifier("startPageSearchField")
      Button(action: openSearch) {
        Image(systemName: "arrow.right")
          .font(.body.weight(.semibold))
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!canSubmitSearch)
      .accessibilityLabel("검색 또는 주소 열기")
      .accessibilityIdentifier("startPageSearchSubmit")
    }
    .padding(.leading, 16)
    .padding(.trailing, 4)
    .padding(.vertical, 4)
    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    .disabled(!isSearchEnabled)
  }

  private func openSearch() {
    guard isSearchEnabled, let url = BrowserModel.url(from: searchText) else { return }
    isSearchFocused = false
    searchText = ""
    onOpen(url)
  }

  private var emptyState: some View {
    VStack(spacing: 16) {
      Image(systemName: "star")
        .font(.system(size: 32, weight: .light))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text("자주 여는 사이트를 추가하세요")
        .font(.headline)
      Button("즐겨찾기 추가") { editor = FavoriteEditorRequest() }
        .buttonStyle(.bordered)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 72)
  }

  private func favoriteTile(_ favorite: BrowserFavorite) -> some View {
    Button { onOpen(favorite.url) } label: {
      VStack(spacing: 10) {
        Text(favorite.monogram)
          .font(.title2.weight(.medium))
          .frame(width: 56, height: 56)
          .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        Text(favorite.displayTitle)
          .font(.subheadline)
          .lineLimit(2)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
      }
      .frame(maxWidth: .infinity, minHeight: 102, alignment: .top)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(favorite.displayTitle)
    .accessibilityHint("\(favorite.domain) 열기")
    .contextMenu {
      Button("편집", systemImage: "pencil") { editor = FavoriteEditorRequest(favorite: favorite) }
      Button("삭제", systemImage: "trash", role: .destructive) { favorites.remove(id: favorite.id) }
    }
    .accessibilityAction(named: "즐겨찾기 편집") { editor = FavoriteEditorRequest(favorite: favorite) }
    .accessibilityAction(named: "즐겨찾기 삭제") { favorites.remove(id: favorite.id) }
  }
}

private struct FavoriteEditorRequest: Identifiable {
  let id = UUID()
  var favorite: BrowserFavorite? = nil
}

private struct FavoriteEditor: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var favorites: FavoritesStore
  private let favorite: BrowserFavorite?
  @State private var title: String
  @State private var address: String
  @FocusState private var isAddressFocused: Bool

  init(favorite: BrowserFavorite?, favorites: FavoritesStore) {
    self.favorite = favorite
    self.favorites = favorites
    _title = State(initialValue: favorite?.title ?? "")
    _address = State(initialValue: favorite?.url.browserDisplayAddress ?? "")
  }

  private var parsedURL: URL? {
    FavoritesStore.normalizedURL(from: favorite?.url.browserAddressInput(address) ?? address)
  }

  private var duplicate: BrowserFavorite? {
    parsedURL.flatMap { url in favorites.favorites.first { $0.id != favorite?.id && $0.url == url } }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("이름 (선택)", text: $title)
            .textInputAutocapitalization(.sentences)
          TextField("사이트 주소", text: $address)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($isAddressFocused)
            .submitLabel(.done)
            .onSubmit(save)
        } footer: {
          if duplicate != nil {
            Text("이미 추가된 주소입니다.")
          } else if !address.isEmpty && parsedURL == nil {
            Text("example.com 또는 http·https 주소를 입력하세요.")
          } else {
            Text("이름을 비워 두면 사이트 주소로 표시됩니다.")
          }
        }
      }
      .navigationTitle(favorite == nil ? "즐겨찾기 추가" : "즐겨찾기 편집")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("취소") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("저장", action: save)
            .disabled(parsedURL == nil || duplicate != nil)
        }
      }
      .onAppear { if favorite == nil { isAddressFocused = true } }
    }
  }

  private func save() {
    guard let url = parsedURL, duplicate == nil else { return }
    if let favorite {
      favorites.update(id: favorite.id, url: url, title: title)
    } else {
      favorites.add(url: url, title: title)
    }
    dismiss()
  }
}
