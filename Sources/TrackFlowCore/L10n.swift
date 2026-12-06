import Foundation

/// UI language. Every user-facing string is written in place as `L("日本語", "English")`, so both languages sit side by
/// side in the code (no key tables to drift out of sync).
public enum AppLanguage: String, CaseIterable, Sendable {
    case ja, en

    /// The language of the Mac (respecting the per-app language in System Settings when the app bundle declares both).
    public static var system: AppLanguage {
        let preferred = Bundle.main.preferredLocalizations.first.flatMap { Bundle.main.localizations.contains($0) ? $0 : nil }
            ?? Locale.preferredLanguages.first ?? "ja"
        return preferred.hasPrefix("ja") ? .ja : .en
    }

    public var locale: Locale { Locale(identifier: self == .ja ? "ja_JP" : "en_US") }
}

public enum L10n {
    /// Set from the app's setting ("system" leaves it nil). Read by every `L(...)`.
    nonisolated(unsafe) public static var override: AppLanguage?
    /// Scoped override for tests (task-local, so parallel tests do not see each other's language).
    @TaskLocal public static var scoped: AppLanguage?

    public static var current: AppLanguage {
        if let s = scoped { return s }
        if let o = override { return o }
        if let env = ProcessInfo.processInfo.environment["TRACKFLOW_LANG"], let l = AppLanguage(rawValue: env) { return l }
        return AppLanguage.system
    }

    /// Settings value: "system", "ja" or "en".
    public static let settingKey = "language"

    /// Applies the stored setting ("system" or missing = follow the Mac).
    public static func apply(setting: String?) {
        override = setting.flatMap(AppLanguage.init(rawValue:))
    }
}

/// The string for the current UI language.
@inline(__always)
public func L(_ ja: String, _ en: String) -> String { L10n.current == .ja ? ja : en }
