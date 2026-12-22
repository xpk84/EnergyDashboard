import Foundation

@_silgen_name("uplrules_openForType")
private func uplrulesOpenForType(
  _ locale: UnsafePointer<CChar>?, _ type: Int32, _ status: UnsafeMutablePointer<Int32>
) -> OpaquePointer?
@_silgen_name("uplrules_select")
private func uplrulesSelect(
  _ rules: OpaquePointer?, _ number: Double, _ keyword: UnsafeMutablePointer<UInt16>?,
  _ capacity: Int32, _ status: UnsafeMutablePointer<Int32>
) -> Int32
@_silgen_name("uplrules_close")
private func uplrulesClose(_ rules: OpaquePointer?)

final class Localization {
  struct Language: Equatable {
    let identifier: String
    let name: String
  }

  static let languageKey = "language"
  static let defaultLanguage = "en"
  static let changed = Notification.Name("ru.devxops.energy-dashboard.languageChanged")

  let defaults: UserDefaults
  let resourcesURL: URL
  private var bundles: [String: Bundle] = [:]

  init(
    preferredLanguage: String? = nil,
    defaults: UserDefaults = UserDefaults(suiteName: "ru.devxops.energy-dashboard") ?? .standard,
    resourcesURL: URL? = Bundle.main.resourceURL
  ) {
    self.defaults = defaults
    self.resourcesURL = resourcesURL ?? URL(fileURLWithPath: "/nonexistent")
    reloadBundles()
    let requested = preferredLanguage ?? defaults.string(forKey: Self.languageKey)
    if let requested, bundles[requested] != nil {
      defaults.set(requested, forKey: Self.languageKey)
    } else {
      defaults.set(Self.defaultLanguage, forKey: Self.languageKey)
    }
  }

  var language: String {
    get {
      let saved = defaults.string(forKey: Self.languageKey) ?? Self.defaultLanguage
      return bundles[saved] == nil ? Self.defaultLanguage : saved
    }
    set {
      let selected = bundles[newValue] == nil ? Self.defaultLanguage : newValue
      guard selected != language else { return }
      defaults.set(selected, forKey: Self.languageKey)
      NotificationCenter.default.post(name: Self.changed, object: nil)
      DistributedNotificationCenter.default().postNotificationName(
        Self.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }
  }

  var locale: Locale { Locale(identifier: language) }

  var availableLanguages: [Language] {
    bundles.keys.sorted { left, right in
      if left == Self.defaultLanguage { return true }
      if right == Self.defaultLanguage { return false }
      return left.localizedStandardCompare(right) == .orderedAscending
    }.map { identifier in
      Language(identifier: identifier, name: text("language.name", language: identifier))
    }
  }

  func text(_ key: String) -> String { text(key, language: language) }

  func text(_ key: String, language requested: String) -> String {
    let selected = bundles[requested] ?? bundles[Self.defaultLanguage]
    let value = selected?.localizedString(forKey: key, value: nil, table: "Localizable") ?? key
    if value != key || requested == Self.defaultLanguage { return value }
    return bundles[Self.defaultLanguage]?.localizedString(
      forKey: key, value: key, table: "Localizable") ?? key
  }

  func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: text(key), locale: locale, arguments: arguments)
  }

  func plural(_ key: String, count: Int) -> String {
    guard let bundle = bundles[language] ?? bundles[Self.defaultLanguage] else { return key }
    if let value = localizedPlural(key, count: count, bundle: bundle, language: language) { return value }
    guard language != Self.defaultLanguage, let english = bundles[Self.defaultLanguage] else { return key }
    return localizedPlural(key, count: count, bundle: english, language: Self.defaultLanguage) ?? key
  }

  private func localizedPlural(_ key: String, count: Int, bundle: Bundle, language: String) -> String? {
    guard let url = bundle.url(forResource: "Localizable", withExtension: "stringsdict"),
      let data = try? Data(contentsOf: url),
      let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let entry = root[key] as? [String: Any],
      let format = entry["NSStringLocalizedFormatKey"] as? String,
      let variableName = format.range(of: "%#@")?.upperBound,
      let variableEnd = format[variableName...].firstIndex(of: "@"),
      let variable = entry[String(format[variableName..<variableEnd])] as? [String: String]
    else { return nil }
    let category = Self.pluralCategory(count, language: language)
    let selected = variable[category] ?? variable["other"]
    return selected.map { String(format: $0, locale: Locale(identifier: language), count) }
  }

  private static func pluralCategory(_ count: Int, language: String) -> String {
    var status: Int32 = 0
    guard let rules = language.withCString({ uplrulesOpenForType($0, 0, &status) }), status <= 0
    else { return "other" }
    defer { uplrulesClose(rules) }
    var keyword = [UInt16](repeating: 0, count: 16)
    let length = uplrulesSelect(rules, Double(count), &keyword, Int32(keyword.count), &status)
    guard status <= 0, length > 0, length <= keyword.count else { return "other" }
    return String(decoding: keyword.prefix(Int(length)), as: UTF16.self)
  }

  func reloadBundles() {
    var discovered: [String: Bundle] = [:]
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: resourcesURL, includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]) else {
      bundles = discovered
      return
    }
    for entry in entries where entry.pathExtension == "lproj" {
      let identifier = entry.deletingPathExtension().lastPathComponent
      guard !identifier.isEmpty, let bundle = Bundle(path: entry.path) else { continue }
      discovered[identifier] = bundle
    }
    bundles = discovered
  }
}

enum L10n {
  static var current = Localization()

  static func configure(
    defaults: UserDefaults = UserDefaults(suiteName: "ru.devxops.energy-dashboard") ?? .standard,
    resourcesURL: URL? = Bundle.main.resourceURL
  ) {
    current = Localization(defaults: defaults, resourcesURL: resourcesURL)
  }

  static var language: String {
    get { current.language }
    set { current.language = newValue }
  }
  static var locale: Locale { current.locale }
  static var languages: [Localization.Language] { current.availableLanguages }
  static func text(_ key: String) -> String { current.text(key) }
  static func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: current.text(key), locale: current.locale, arguments: arguments)
  }
  static func plural(_ key: String, count: Int) -> String { current.plural(key, count: count) }
}
