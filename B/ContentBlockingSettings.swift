import SwiftUI

struct ContentBlockingSettings: View {
  @ObservedObject private var blocker = ContentBlockerStore.shared
  let onReload: () -> Void

  var body: some View {
    Section {
      Toggle("광고·추적 차단", isOn: $blocker.isEnabled)
      Toggle("필터 자동 업데이트", isOn: $blocker.automaticUpdates)
      updateButton
      statusDetails
      if blocker.hasRules {
        Button("현재 페이지 새로고침", action: onReload)
      }
    } header: {
      Text("광고 차단")
    } footer: {
      Text("자동 업데이트는 앱을 사용할 때 4일 간격으로 확인하며, 저전력 모드에서는 미룹니다. 변경한 필터는 다음 페이지부터 적용됩니다. 이미 열린 페이지는 새로고침해 주세요.")
    }

    Section {
      ForEach(blocker.statistics, id: \.name) { item in
        subscriptionRow(item)
      }
      if blocker.statistics.isEmpty {
        Text("EasyList · EasyPrivacy")
      }
      Link("EasyList 원본 목록", destination: URL(string: "https://easylist.to/easylist/easylist.txt")!)
      Link("EasyPrivacy 원본 목록", destination: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!)
      Link("필터 목록 저작권·라이선스", destination: URL(string: "https://easylist.to/pages/licence.html")!)
    } header: {
      Text("필터 목록")
    } footer: {
      Text("EasyList 작성자들의 광고·추적 차단 목록을 사용합니다. 일반 요청 차단·예외·요소 숨김 규칙을 변환하며, 스크립트·리디렉션 등 지원하지 않는 고급 규칙은 제외합니다. 모든 광고가 차단되는 것은 아닙니다.")
    }
    .task { await blocker.prepare() }
  }

  private var updateButton: some View {
    Button {
      Task { await blocker.updateFilters() }
    } label: {
      HStack {
        Text(blocker.isUpdating ? "필터 업데이트 중…" : "지금 필터 업데이트")
        Spacer()
        if blocker.isUpdating { ProgressView() }
      }
    }
    .disabled(blocker.isUpdating || !blocker.isPrepared)
  }

  private var statusDetails: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(blocker.status)
        .foregroundStyle(.secondary)
      if let date = blocker.lastUpdated {
        Text("마지막 업데이트: \(date.formatted(date: .abbreviated, time: .shortened))")
      }
      if let date = blocker.lastChecked {
        Text("마지막 확인: \(date.formatted(date: .abbreviated, time: .shortened))")
      }
      if blocker.hasRules {
        Text("WebKit 규칙 \(blocker.ruleCount.formatted())개")
      }
      if let error = blocker.errorMessage {
        Text(error).foregroundStyle(.red)
      }
    }
    .font(.caption)
    .accessibilityElement(children: .combine)
  }

  private func subscriptionRow(_ item: ContentFilterConverter.Statistics) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(item.name)
      Text("변환 \(item.converted.formatted())개 · 제외 \(item.skipped.formatted())개")
        .font(.caption)
        .foregroundStyle(.secondary)
      if !item.version.isEmpty {
        Text("버전 \(item.version)")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
  }
}
