import Foundation
import Testing
@testable import TrailData
@testable import TrailDomain
@testable import TrailFeatures

@Suite("Siri Webpage Teaching, Spoken Summary Cleaning, and Background SQLite Entity Resolution")
struct SiriWorkflowTests {

    @Test("StudyRepository.submitSiri persists sourceTitle, bounds oversized webpage text safely, and freezes source=siri envelope")
    func submitSiriStoresSourceTitleAndBoundsLargeWebpage() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-siri-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try StudyRepository(directory: tempDir)
        let hugeWebpage = String(repeating: "Teams often gloss over subtle edge cases when shipping fast. ", count: 700)
        #expect(hugeWebpage.utf8.count > 40_000)

        let (eventID, commandID) = try await repo.submitSiri(
            original: hugeWebpage,
            context: "Surrounding article section on launch readiness.",
            sourceTitle: "Engineering Weekly — Shipping Checklist",
            question: "讲讲这页英文里的重点表达"
        )

        let studies = try await repo.studies()
        let saved = try #require(studies.first(where: { $0.id == eventID }))
        #expect(saved.resolvedSource == "siri")
        #expect(saved.latestInput.sourceTitle == "Engineering Weekly — Shipping Checklist")
        #expect(saved.latestInput.selectedText.utf8.count <= 24 * 1024)
        #expect(saved.latestInput.selectedText.contains("gloss over subtle edge cases"))

        let queued = try #require(try await repo.nextCommand())
        #expect(queued.id == commandID)
        let frozen = try await repo.freeze(queued)
        let obj = try #require(try JSONSerialization.jsonObject(with: frozen) as? [String: Any])
        let payload = try #require(obj["payload"] as? [String: Any])
        #expect(payload["source"] as? String == "siri")
        let inputObj = try #require(payload["input"] as? [String: Any])
        #expect(inputObj["source_title"] as? String == "Engineering Weekly — Shipping Checklist")
        #expect((inputObj["selected_text"] as? String)?.contains("gloss over") == true)
    }

    @Test("SiriStudy.spokenSummary extracts spoken intro before --- divider and strips Markdown syntax cleanly")
    func spokenSummaryStripsMarkdownAndStopsAtDivider() {
        let rawMarkdown = """
        ### 页面核心意思
        这页英文讲的是：团队在快速上线时，常常把隐蔽的边界问题**一带而过**（`gloss over`），直到用户反弹才补救。

        ---

        ### 重点表达：gloss over
        - 画面感：像刷一层亮漆盖住瑕疵。
        - 原创例句：> Don't gloss over the risks.
        """
        let summary = SiriStudy.spokenSummary(from: rawMarkdown)
        #expect(!summary.contains("#"))
        #expect(!summary.contains("**"))
        #expect(!summary.contains("`"))
        #expect(!summary.contains("---"))
        #expect(!summary.contains("像刷一层亮漆"))
        #expect(summary.contains("团队在快速上线时"))
        #expect(summary.contains("gloss over"))
    }

    @MainActor
    @Test("TrailRootView.resolveSiriTargets returns SQLite disk studies even when background memoryStudies is empty")
    func backgroundSiriTargetResolutionReadsDiskStudies() async throws {
        guard #available(iOS 27.3, macOS 27.3, *) else { return }

        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lingotrail-siri-bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try StudyRepository(directory: tempDir)
        let (eventID, _) = try await repo.submitSiri(
            original: "We can tap into their experience.",
            context: "Onboarding guide",
            sourceTitle: "Team Playbook",
            question: "tap into 怎么用"
        )
        let diskStudies = try await repo.studies()

        let targets = TrailRootView.resolveSiriTargets(
            capture: nil,
            memoryStudies: [],
            diskStudies: diskStudies
        )
        #expect(targets.count == 1)
        #expect(targets[0].id == eventID)
        #expect(targets[0].selectedText == "We can tap into their experience.")
        #expect(targets[0].sourceTitle == "Team Playbook")
        #expect(targets[0].sourceKind == "record")
    }
}
