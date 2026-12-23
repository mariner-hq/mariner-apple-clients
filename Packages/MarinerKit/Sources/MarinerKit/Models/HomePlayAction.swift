public enum HomePlayAction: Sendable {
    case play, resume

    public init(hasProgress: Bool, local: Bool, serverAllowsResume: Bool) {
        self = hasProgress && (local || serverAllowsResume) ? .resume : .play
    }

    public func title(in strings: AppStrings) -> String {
        self == .resume ? strings.home.resume : strings.common.play
    }

    public func label(for title: String, in strings: AppStrings) -> String {
        self == .resume ? "\(strings.home.resume), \(title)" : strings.playNamed(title)
    }
}
