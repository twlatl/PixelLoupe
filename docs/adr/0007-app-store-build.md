# The App Store build is a second target

PixelLoupe ships two ways: a Developer ID build from GitHub that updates itself with Sparkle, and an App Store build
(RAW-333). The App Store build has to run in the App Sandbox, and it must not update itself: App Review rejects apps
that do, and Sparkle can't install an update from the sandbox anyway. The question is how one project builds both.

## Decision

The **PixelLoupe App Store** target builds from the same source folder (both targets share the synchronized
`PixelLoupe` group, so a new file is in both) and differs only in what it's built with:

- **Entitlements**: `Config/PixelLoupe-AppStore.entitlements`, with the App Sandbox. The Developer ID build isn't
  sandboxed.
- **`APP_STORE`** in `SWIFT_ACTIVE_COMPILATION_CONDITIONS`. Only `Updates.swift` uses it: without Sparkle there's no
  `import Sparkle` and no `SparkleUpdater`, and the updater is `NoUpdater`, so Check for Updates… and Settings' update
  options don't appear.
- **No Sparkle package product.** The target doesn't link or embed it at all.
- **No `SU` keys**: its Leave Out Sparkle build phase deletes them from the built Info.plist, so there's one
  `Config/Info.plist` to keep up to date. The same phase fails the build if the plist still has an `SU` key, if
  `Sparkle.framework` is in the app, or if any binary in it links Sparkle. CI builds the target on every pull request.
- **Product**: `PixelLoupe.app`, with the same bundle identifier, built into `$(CONFIGURATION)-AppStore` so it doesn't
  overwrite the Developer ID build.

Everything else, sandbox or not, is decided at run time, not compile time. Security-scoped bookmarks are made and
kept in both builds; prompts for access appear only when `FolderAccess.isSandboxed` (RAW-334). A bug fixed for one
build is fixed for both.

## Alternatives

- **A build configuration of the one target.** Xcode can't link a package product in some configurations and not
  others. Weak-linking Sparkle and deleting it from the bundle afterwards leaves its references in the binary, which
  App Review's scan finds.
- **Deciding everything at run time**, with Sparkle linked but not started when sandboxed. Same problem: Sparkle would
  still ship in the App Store build.
- **A preprocessed Info.plist per build.** The C preprocessor reads the `//` in `SUFeedURL` as a comment, and two
  plists drift.

## Consequences

- Build settings that should match (version, Metal flags, concurrency settings) are set in both targets. Change one,
  change the other.
- `Scripts/release.sh` sets `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` on the command line for the Developer ID
  build; an App Store archive should be given the same values, so a submission is the same version as the GitHub
  release of that commit. Nothing builds or uploads the App Store archive yet.
- Unit tests run against the Developer ID build (the test host is `PixelLoupe.app` from the PixelLoupe target).
  `APP_STORE` code isn't covered by them; it is one `#if` in `Updates.swift`, and CI building the target checks it
  compiles.
