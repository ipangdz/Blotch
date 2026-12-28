// Optional, one-time import from a pre-release build with a different bundle ID.
// Run from the repository root with the old .app as the only argument.
import AppKit

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2,
      let previous = Bundle(path: CommandLine.arguments[1]),
      previous.object(forInfoDictionaryKey: "CFBundleName") as? String == "Blotch",
      previous.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "Blotch",
      let old = previous.bundleIdentifier, old.lowercased().hasSuffix(".blotch"),
      let current = NSDictionary(contentsOfFile: "assets/Info.plist")?["CFBundleIdentifier"] as? String,
      current == "dev.blotch.app", old != current else {
    stop("Pass the path to a Blotch preview with the old bundle identifier.")
}
for id in [old, current] where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
    stop("Quit both previews before importing preferences.")
}
let store = UserDefaults.standard
guard let source = store.persistentDomain(forName: old), source["brightness"] != nil else {
    stop("No previous Blotch profile found.")
}
// Browser registrations and OS permissions are specific to the original app.
// Never write over a value that already exists in the new profile.
let selected = source.filter { key, _ in
    !key.hasPrefix("NS") && !key.hasPrefix("Apple") && !key.hasPrefix("com.apple.") &&
    !["registeredChrome", "registeredWebKitZip"].contains(key)
}
let existing = store.persistentDomain(forName: current) ?? [:]
let additions = selected.filter { existing[$0.key] == nil }
if !additions.isEmpty {
    store.setPersistentDomain(existing.merging(additions) { saved, _ in saved }, forName: current)
    guard store.synchronize(), let saved = store.persistentDomain(forName: current),
          NSDictionary(dictionary: existing).isEqual(to: saved.filter { existing[$0.key] != nil }),
          NSDictionary(dictionary: additions).isEqual(to: saved.filter { additions[$0.key] != nil }) else {
        stop("Could not verify the new profile. The old profile is unchanged.")
    }
}
print("Imported \(additions.count) settings. Existing settings and the old profile are unchanged.")
