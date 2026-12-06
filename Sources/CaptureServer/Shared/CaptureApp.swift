import AppKit

let captureBundleIdentifier = "com.sirstudio.QuickNote"

// Whether the Capture app is running on this Mac. Only the app syncs the store with iCloud,
// so while it is not running the store neither receives nor sends changes. The server never
// launches or activates it.
func captureAppRunning() -> Bool {
  !NSRunningApplication.runningApplications(withBundleIdentifier: captureBundleIdentifier).isEmpty
}
