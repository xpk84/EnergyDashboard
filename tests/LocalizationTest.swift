import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
  print("PASS: \(message)")
}

@main struct LocalizationTest {
  static func main() {
    let suite = "ed.localization.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent("localization", isDirectory: true)
    let english = Localization(preferredLanguage: nil, defaults: defaults, resourcesURL: resources)
    require(english.language == "en", "English is the explicit first-run default")
    require(english.text("language.english") == "English", "English pack lookup")
    require(english.text("nav.discharge") == "Discharge", "English UI lookup")

    english.language = "ru"
    let russian = Localization(preferredLanguage: nil, defaults: defaults, resourcesURL: resources)
    require(russian.language == "ru", "selected language persists")
    require(russian.text("nav.discharge") == "Разряд", "Russian pack lookup")
    require(russian.plural("settings.retention.days", count: 1) == "1 день", "Russian plural one")
    require(russian.plural("settings.retention.days", count: 2) == "2 дня", "Russian plural few")
    require(russian.plural("settings.retention.days", count: 5) == "5 дней", "Russian plural many")
    require(russian.plural("archive.measurementCount", count: 1) == "1 замер", "Russian measurement one")
    require(russian.plural("archive.measurementCount", count: 2) == "2 замера", "Russian measurement few")
    require(russian.plural("archive.measurementCount", count: 5) == "5 замеров", "Russian measurement many")

    russian.language = "en"
    require(russian.plural("settings.sessions", count: 1) == "1 session", "English plural one")
    require(russian.plural("settings.sessions", count: 2) == "2 sessions", "English plural other")

    defaults.set("zz", forKey: Localization.languageKey)
    let unsupported = Localization(preferredLanguage: nil, defaults: defaults, resourcesURL: resources)
    require(unsupported.language == "en", "unsupported saved language falls back to English")
    require(unsupported.availableLanguages.map(\.identifier).contains("en"), "English is discoverable")
    require(unsupported.availableLanguages.map(\.identifier).contains("ru"), "Russian is discoverable")
    require(unsupported.text("missing.test.key") == "missing.test.key", "missing key fails visibly after English fallback")
  }
}
