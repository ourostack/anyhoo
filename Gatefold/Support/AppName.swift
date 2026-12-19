import Foundation

/// The name people see, read from CFBundleDisplayName so a rename is Info.plist and identity.json only.
let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Anyhoo"
