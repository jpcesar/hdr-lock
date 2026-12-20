import Foundation

/// Localized text from Resources/<lang>.lproj/Localizable.strings.
/// English is the development language; macOS picks the user's language when a
/// translation exists. Mode labels ("10-bit HDR10 RGB Full Range") stay in English:
/// they are the technical names, the same in every display tool.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    return args.isEmpty ? format : String(format: format, locale: Locale.current, arguments: args)
}
