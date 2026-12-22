import Foundation

@main struct LocalizationPluralProbe {
  static func main() {
    guard CommandLine.arguments.count == 3 else { exit(2) }
    let language = CommandLine.arguments[1]
    let resources = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let defaults = UserDefaults(suiteName: "ed.localization.plural-probe.\(UUID().uuidString)")!
    let localization = Localization(preferredLanguage: language, defaults: defaults, resourcesURL: resources)
    guard localization.language == language else { exit(3) }
    let expected = [0: "0 de sesiuni", 1: "1 sesiune", 2: "2 de sesiuni", 20: "20 sesiuni", 101: "101 de sesiuni"]
    for (count, value) in expected where localization.plural("settings.sessions", count: count) != value {
      fputs("FAIL: Romanian plural \(count): \(localization.plural("settings.sessions", count: count))\n", stderr)
      exit(1)
    }
    print("PASS: ICU plural categories apply to a data-only Romanian pack")
  }
}
