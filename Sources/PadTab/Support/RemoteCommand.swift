import Foundation

/// 다른 프로세스(터미널, 단축어, 다른 제스처 앱)에서 떠 있는 PadTab 을 조종하는 통로.
enum RemoteCommand: String {
    case toggle
    case show
    case hide
    case settings

    static let notificationName = Notification.Name("com.tndnjstl.padtab.command")

    static func fromArguments(_ args: [String]) -> RemoteCommand? {
        for arg in args.dropFirst() where arg.hasPrefix("--") {
            if let c = RemoteCommand(rawValue: String(arg.dropFirst(2))) { return c }
        }
        return nil
    }

    /// 시험용: PadTab --debug "search 사파" → 떠 있는 PadTab 의 런치패드 상태를 바꾼다
    static func debugPayload(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "--debug"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func postDebug(_ payload: String) {
        DistributedNotificationCenter.default().postNotificationName(
            notificationName, object: "debug:" + payload, userInfo: nil, deliverImmediately: true)
    }

    static func post(_ command: RemoteCommand) {
        DistributedNotificationCenter.default().postNotificationName(
            notificationName, object: command.rawValue, userInfo: nil, deliverImmediately: true)
    }

    static func fromURL(_ url: URL) -> RemoteCommand? {
        // padtab://toggle, padtab://settings ...
        guard url.scheme == "padtab" else { return nil }
        let key = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if key == "launchpad" { return .toggle }
        return RemoteCommand(rawValue: key)
    }
}
