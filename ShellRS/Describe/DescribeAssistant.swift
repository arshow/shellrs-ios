import Foundation
import ShellRSCore

/// AI 助手's failures and notes, worded as the desktop words them (its
/// locales/assistant.yml): the core types them, with no words of its own.
extension Describe {
    /// What stands in the way of saving a model service.
    static func aiProvider(_ problem: AiProviderProblem) -> String {
        switch problem {
        case .name:
            String(localized: "请填写名称")
        case .baseUrl:
            String(localized: "请填写以 http:// 或 https:// 开头的地址")
        case .model:
            String(localized: "请至少添加一个模型")
        }
    }

    /// What a model service's failure means for the user, with what the
    /// service said after it.
    static func provider(_ kind: ProviderErrorKind, serviceMessage: String?) -> String {
        let what =
            switch kind {
            case .keyRejected:
                String(localized: "API Key 被拒绝：检查 Key 是否正确、是否有权使用这个模型")
            case .notFound:
                String(localized: "地址或模型名不对")
            case .quotaExhausted:
                String(localized: "账户余额或额度用完了")
            case .rateLimited:
                String(localized: "请求太频繁，稍后再试")
            case .overloaded:
                String(localized: "模型服务繁忙，稍后再试")
            case .contextTooLong:
                String(localized: "对话太长，模型装不下，请新建对话")
            case .badRequest:
                String(localized: "模型服务拒绝了这个请求")
            case .serverError:
                String(localized: "模型服务出错了")
            case .network:
                String(localized: "连不上模型服务")
            case .timeout:
                String(localized: "模型服务响应超时")
            case .protocol:
                String(localized: "模型服务的回答看不懂：检查地址和接口类型")
            }
        guard let detail = serviceMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
            !detail.isEmpty
        else {
            return what
        }
        return String(localized: "\(what)（\(detail)）")
    }

    /// Why a conversation could not go on.
    static func assistant(_ failure: AssistantFailure) -> String {
        switch failure {
        case .provider(let kind, _, let serviceMessage):
            provider(kind, serviceMessage: serviceMessage)
        case .store(let detail):
            String(localized: "对话未能保存：\(detail)")
        case .notFound:
            String(localized: "这个对话已经不在了")
        }
    }

    /// Why a conversation could not start, a model service be tried, or the
    /// conversations be read.
    static func assistant(_ error: Error) -> String {
        guard let error = error as? AssistantError else {
            return error.localizedDescription
        }
        switch error {
        case .NoProvider:
            return String(localized: "这个模型服务已经删除了，请换一个模型")
        case .NotConnected:
            return String(localized: "终端没有连接")
        case .Unavailable(let detail):
            return String(localized: "AI 助手现在不可用：\(detail)")
        case .Provider(let kind, _, let serviceMessage):
            return provider(kind, serviceMessage: serviceMessage)
        case .Closed:
            return String(localized: "已关闭")
        case .Internal(let detail):
            return detail
        }
    }

    /// Whether `error` is the model service turning the key down: the way
    /// out is its form.
    static func keyRejected(_ error: Error) -> Bool {
        if case .Provider(.keyRejected, _, _) = error as? AssistantError {
            return true
        }
        return false
    }

    /// The note a turn that did not simply end leaves under it; none for
    /// one that did.
    static func turnEnd(_ end: TurnEnd) -> String? {
        switch end {
        case .done:
            nil
        case .refused:
            String(localized: "模型拒绝了这个请求。")
        case .stopped:
            String(localized: "已停止。")
        case .stepLimit:
            String(localized: "这一轮已经执行了很多步，要继续吗？")
        case .maxTokens:
            String(localized: "回答达到了长度上限，可以让它继续。")
        case .contextFull:
            String(localized: "这个对话太长了，模型装不下。请新建一个对话。")
        }
    }
}
