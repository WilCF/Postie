import Foundation
import Testing

struct UpdaterTests {
    @Test("The fork build disables automatic update checks so it does not overwrite with upstream releases")
    func automaticChecksDefault() {
        // Check the packaged configuration Sparkle reads, not a test fixture or live user defaults.
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == false)
    }
}
