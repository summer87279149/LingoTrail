import Foundation

package struct RemoteModelOption: Codable, Identifiable, Equatable, Sendable {
    package init(
        alias: String,
        vendor: String,
        displayName: String,
        model: String,
        images: Bool,
        reasoningEffort: String? = nil
    ) {
        self.alias = alias
        self.vendor = vendor
        self.displayName = displayName
        self.model = model
        self.images = images
        self.reasoningEffort = reasoningEffort
    }

    package let alias: String
    package let vendor: String
    package let displayName: String
    package let model: String
    package let images: Bool
    package let reasoningEffort: String?

    package var id: String { alias }

    package var shortVendorTitle: String {
        switch vendor {
        case "chatgpt-web": "ChatGPT"
        case "deepseek": "DeepSeek"
        case "gemini": "Gemini"
        case "anthropic": "Claude"
        case "openai": "OpenAI"
        default: displayName
        }
    }

    package var effortSummary: String? {
        switch reasoningEffort {
        case "minimal": "极简思考"
        case "low": "低思考快答"
        case "medium": "中等思考"
        case "high": "深度思考"
        default: nil
        }
    }

    package var capabilitySummary: String {
        let base: String
        if vendor == "chatgpt-web" {
            base = "走家里电脑已登录的 ChatGPT 网页 · 支持直接看照片"
        } else if images {
            base = "官方接口直连 · 支持直接看照片"
        } else {
            base = "官方接口直连 · 拍照时由 Mac 先认出英文再交给它讲"
        }
        if let effort = effortSummary {
            return "\(base)（\(effort)）"
        }
        return base
    }
}

package struct RemoteModelSettings: Codable, Equatable, Sendable {
    package init(
        english: String,
        siri: String,
        siriFollowsEnglish: Bool,
        options: [RemoteModelOption]
    ) {
        self.english = english
        self.siri = siri
        self.siriFollowsEnglish = siriFollowsEnglish
        self.options = options
    }

    package let english: String
    package let siri: String
    package let siriFollowsEnglish: Bool
    package let options: [RemoteModelOption]

    package var activeEnglishOption: RemoteModelOption? {
        options.first { $0.alias == english }
    }

    package var activeSiriOption: RemoteModelOption? {
        options.first { $0.alias == siri }
    }

    package var toolbarBadgeTitle: String {
        activeEnglishOption?.shortVendorTitle ?? english
    }

    package var hasGeminiOption: Bool {
        options.contains { $0.vendor == "gemini" }
    }
}

package struct RemoteModelSettingsUpdate: Codable, Equatable, Sendable {
    package init(english: String? = nil, siri: String? = nil) {
        self.english = english
        self.siri = siri
    }

    package let english: String?
    package let siri: String?
}
