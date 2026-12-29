import Foundation

// Process-only override. Do not write the user's language preferences.
func useEnglish() {
    let preferences = UserDefaults.standard
    let domain = UserDefaults.argumentDomain
    var arguments = preferences.volatileDomain(forName: domain)
    arguments["AppleLanguages"] = ["en"]
    preferences.removeVolatileDomain(forName: domain)
    preferences.setVolatileDomain(arguments, forName: domain)
}
