import SwiftUI

struct TabGroupRetentionSettings: View {
  @ObservedObject var browser: BrowserModel

  var body: some View {
    List {
      Section {
        ForEach(browser.groups) { group in
          Toggle(group.name, isOn: Binding(
            get: { group.hasUnlimitedTabRetention },
            set: { browser.setUnlimitedTabRetention($0, for: group.id) }
          ))
        }
      } footer: {
        if browser.isRetainedTabLimitUnlimited {
          Text("현재 모든 그룹의 활성 탭 수가 제한 없음입니다. ‘활성 탭’에서 ‘제한 없음’을 끄면 여기서 켠 그룹만 한도에서 제외됩니다.")
        } else {
          Text("켠 그룹은 활성 탭 수 한도에서 제외됩니다. 나머지 그룹의 일반 탭은 합쳐서 최대 \(browser.retainedTabLimit)개까지 유지합니다.")
        }
      }
    }
    .disabled(browser.isClearingData)
    .navigationTitle("제한 없는 탭 그룹")
  }
}

struct TabGroupSettings: View {
  @ObservedObject var browser: BrowserModel
  @State private var pendingDeletion: BrowserTabGroup?

  var body: some View {
    List {
      Section {
        ForEach(browser.groups) { group in
          HStack {
            Text(group.name)
            Spacer()
            if group.id == browser.selectedGroupID { Image(systemName: "checkmark").foregroundStyle(.secondary) }
          }
          .deleteDisabled(browser.groups.count == 1)
        }
        .onMove { source, destination in
          var groups = browser.groups
          groups.move(fromOffsets: source, toOffset: destination)
          browser.reorderGroups(groups.map(\.id))
        }
        .onDelete { indices in
          if let index = indices.first { pendingDeletion = browser.groups[index] }
        }
      } footer: {
        Text("오른쪽 손잡이를 끌어 순서를 바꿀 수 있습니다. 그룹을 삭제하면 해당 그룹의 탭·방문 기록·쿠키와 사이트 컨테이너도 삭제됩니다. 최소 한 개의 그룹은 유지됩니다.")
      }
      if browser.isDeletingGroup { ProgressView("그룹 삭제 중…") }
      if let message = browser.statusMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
    }
    .environment(\.editMode, .constant(.active))
    .disabled(browser.isClearingData)
    .navigationTitle("탭 그룹 관리")
    .confirmationDialog("탭 그룹을 삭제할까요?", isPresented: Binding(
      get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
    ), titleVisibility: .visible, presenting: pendingDeletion) { group in
      Button("그룹 삭제", role: .destructive) { Task { await browser.deleteGroup(group.id) } }
    } message: { group in
      Text("\(group.name) 그룹의 모든 탭과 로그인 정보를 삭제합니다.")
    }
  }
}
