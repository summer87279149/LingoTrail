# iPhone Duo redesign notes
Journey: TabView(学习 / 录音 / 词库) -> NavigationSplitView -> StudyDetailView / WatchRecordingsView / VocabularyLibraryView / CaptureView / SettingsView
Stack: SwiftUI + TCA, iOS 27.0 deployment target, Xcode 27.3 / iOS 27.3 SDK
Stage: 5  Next: Verify unfolded inner display, Split View multitasking, and physical camera rotation on iPhone Duo hardware

## Findings
- TrailRootView: Change — single NavigationStack + modals + maxWidth 650 + bottom full-width bar; adopted TabView(.sidebarAdaptable) + NavigationSplitView + safe-area FloatingCameraButton [HIG, T461, T462, T463, T466]
- WatchRecordingsView: Change — bottom HStack fought Duo vertical bar, missing tint, ellipsis.circle custom menu; moved selection actions to managed toolbar + ToolbarOverflowMenu + top preview strip [HIG, T462, T466]
- StudyDetailView & MarkdownAnswer: Change — maxWidth 650, custom menu, fixed markdown sizes; adopted Dynamic Type metrics, ToolbarOverflowMenu, clean promptBar [HIG typography, T462]
- VocabularyLibraryView & SettingsView: Change — modal-only library and maxWidth 650; promoted Vocabulary to NavigationSplitView tab [HIG, T466]
- CameraCapture & CaptureView: Change — UIDevice orientation math and crowded landscape bar; adopted AVCaptureDevice.RotationCoordinator and compact-height trailing bar [T461, T462, T465]
- TrailStyle: Change — lime was gray tertiarySystemFill; restored adaptive teal/lime palette and Liquid Glass FloatingCameraButton [HIG color, dark-mode, materials]

## Decisions
- Top navigation & inner split: recommended TabView(.sidebarAdaptable) + per-tab NavigationSplitView; chosen A (user, 2026-12-02)
- Camera entry: recommended pinned toolbar button; chosen B keep floating bottom-trailing button inside safe area (user, 2026-12-02)
- Watch transcript selection actions: recommended managed toolbar + selection preview strip; chosen A (user, 2026-12-02)
- Bilingual line hierarchy: recommended Chinese original on top + idiomatic English below; chosen A (user, 2026-12-02)

## Done / verified
- LingoTrailCore Xcode test suite on iPhone Duo simulator (2B8F1CE7): 24 tests in 5 suites passed
- Full LingoTrail app built on iOS 27.3 SDK without modifying Xcode signing settings (`git diff LingoTrail.xcodeproj` empty)
- Outer display Light + Dark Mode screenshots verified on iPhone Duo simulator: vertical tab bar, vertical toolbar + overflow menu, and safe-area FloatingCameraButton aligned cleanly
- Not run: unfolded inner display / Split View / RTL / Reduce Transparency interactive UI run and physical camera rotation check
