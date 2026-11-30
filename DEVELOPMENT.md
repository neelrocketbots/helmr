# Developing Helmr

Requirements: Xcode with Swift 6.2 or later (Xcode 26 or later), XcodeGen (`brew install xcodegen`), an Apple silicon Mac.

One-time: create `Local.xcconfig` in the repo root with `DEVELOPMENT_TEAM = <your team id>`.
It is untracked. Without it, add `CODE_SIGN_IDENTITY=-` to the `xcodebuild` command.

    # core tests
    swift test --package-path Packages/HelmrCore

    # launchd integration tests (start and stop a throwaway sleep service)
    HELMR_LAUNCHD_TESTS=1 swift test --package-path Packages/HelmrCore --filter LaunchAgentService

    # Keychain test (writes and deletes one throwaway item in the login keychain)
    HELMR_KEYCHAIN_TESTS=1 swift test --package-path Packages/HelmrCore --filter keychainTokenStore

    # app
    xcodegen generate
    xcodebuild -project Helmr.xcodeproj -scheme Helmr -configuration Debug -derivedDataPath build build
    open build/Build/Products/Debug/Helmr.app

    # launch check: builds everything, shows no window, exits 0 after two seconds
    build/Build/Products/Debug/Helmr.app/Contents/MacOS/Helmr --smoke

    # every panel state side by side, in a window (Debug builds only)
    open build/Build/Products/Debug/Helmr.app --args --gallery

    # the same gallery rendered to PNG files, light and dark, without launching the app
    HELMR_GALLERY_DIR="$PWD/.worktrees/_bench/gallery" swift test --package-path Packages/HelmrCore --filter rendersTheGallery

    # idle benchmark: the real fleet and app model, headless, against in-process fakes of
    # GitHub and launchd; reports CPU, memory, wake-ups and panel build time against the
    # spec's budgets. Takes the given minutes plus a few seconds. Run it from the repo root.
    swift run -c release --package-path Packages/HelmrCore helmr-bench --runners 3 --minutes 10 --out docs/perf/<date>-bench.md
    # a quick check while developing
    swift run --package-path Packages/HelmrCore helmr-bench --minutes 1

The benchmark contacts no network, spawns no `launchctl`, and keeps its files in
`.worktrees/_bench/bench-home` (emptied at each run) and its settings in the defaults domain
`app.helmr.bench`. With `--home`, the folder must be missing, empty, or one the bench made;
anything else stops it and nothing is deleted. Leave the Mac awake and otherwise idle while it runs.

Run one test command at a time. Never point a test at a real runner folder.
