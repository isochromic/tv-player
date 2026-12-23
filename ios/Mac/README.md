# Mac app files

XcodeGen writes the Mac app's `Info.plist` and `Kroma.entitlements` here from `project.yml`
(target `KromaMac`), like the iPhone app's `Orka/Info.plist`. They are generated; the committed copies are for Xcode Cloud, so change `project.yml`, not these.
The Mac app's code is the shared `Orka/` folder; Mac-only differences live behind
`#if os(macOS)` / `#if canImport(UIKit)` (see `Orka/Platform/Platform.swift`).
