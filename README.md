# B

[한국어 README](README.ko.md)

B is a personal browser for iPhone 16, built with SwiftUI and WebKit. Swipe left from the right edge of the screen to open the tab menu and page controls. The app’s menu labels are in Korean.

## Browsing

| Action | How to do it |
| --- | --- |
| Enter an address or search | Use the field at the bottom of the start page. While browsing, open the menu and tap the current tab’s address. Search terms go to Google. |
| Switch tabs | Tap another tab in the menu, or scroll through the previews and lift your finger to open the page in view. |
| Open a link in a new tab | Long-press the link and choose **새 탭에서 열기**. B switches to the new tab. |
| Open a link in the background | Long-press the link and choose **백그라운드 탭에서 열기**. B adds the link as a tab in the same group and keeps your current page on screen. |
| Go back or reload | Swipe right from the left edge to go back. Pull down at the top of a webpage to reload it. |

You can type internationalized domains such as `예시.한국` and paths such as `example.com/한글` directly. The Korean characters remain readable when you edit the address again.

## Tab groups and memory

Use the `+` below the gear icon to create a group. Tap a group name at the top of the menu to switch groups. Each group has its own cookies and site data, so you can use different accounts on the same site. **방문 기록·사이트 데이터 삭제** clears the current group’s history and site data and replaces its tabs with one start page.

Open **설정 → 활성 탭** to choose how many tabs B keeps in memory. The default is **3** across all groups. Tabs released from memory stay in the list and reopen when you select them.

- Turn on **제한 없음** to remove the limit for all groups.
- Use **제한 없는 탭 그룹** to exempt specific groups while the others continue to share the limit.
- Use the pin button (**Keep Alive 고정**) in the tab menu to exempt a single tab.

When iOS reports low memory, B can unload unpinned background tabs, including those in unlimited groups.

## Page tools

- Tap the star in the tab menu to save the current page to your favorites. Long-press a favorite on the start page to edit or delete it.
- In **웹사이트 번역**, choose a language and tap **페이지 번역** to translate page text on your device. Download a language pack if prompted. Choose **원문 보기** to restore the original text.
- When a download finishes, choose where to save it in Files.
- Turn on **광고·추적 차단** in Settings to block ads and trackers using WebKit rules from EasyList and EasyPrivacy. You can update the lists manually or turn on automatic updates.

## Build and run

The deployment target is **iOS 27.0**. The simulator build was verified with **Xcode 27.2**.

1. On a Mac, open `B.xcodeproj` and select the **B** scheme.
2. Choose an iPhone simulator or a connected iPhone running iOS 27.0 or later. For a physical device, select your development team under **Signing & Capabilities** in the **B** target.
3. Press **⌘R** to build and launch the app.

You can also build for the simulator from the repository root.

```sh
xcodebuild -project B.xcodeproj -scheme B -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build
```
