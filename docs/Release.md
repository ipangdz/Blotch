# Build and review Blotch

## Local DMG

Use Apple Silicon, Xcode with the macOS 26 SDK or newer, Git, CMake and Python 3 with venv and pip. Install Node.js for tests, FFmpeg for motion and video checks, and rsvg-convert only to regenerate the icon. The DMG build downloads the pinned wheels in [dmg-requirements.txt](../tools/dmg-requirements.txt) from PyPI and checks their hashes. Run `make setup` and then run the following commands.

```sh
make APP=.build/review/Blotch.app welcome
make APP=.build/review/Blotch.app dmg
make update-test
```

The DMG in `dist` contains the app and an Applications shortcut. The disk image build uses a Python virtual environment under `.build`. Neither Python nor a package manager is required at runtime. The normal build is ad hoc signed. It has no remote channel, does not load Sparkle and makes no update checks. It is for local review. A first-time public install will need the signed channel build.

The tour uses the actual panel with sample data. Inspect the five steps, select **Short** and **Always Dark**, then reopen **Settings → Appearance**. Older profiles keep their settings. **Settings → Updates → Replay tour** opens it again. The local build shows **Local preview**. **What’s New** starts closed and displays one selected version. To add a release, prepend a version and three short English notes to [Changes.json](../assets/Changes.json), update the display version in [Info.plist](../assets/Info.plist), [package.blood](../src/package.blood) and the [extension manifest](../extension/manifest.json), and increase the numeric build.

`make update-test` uses two disposable app bundles, a temporary signing key, a local HTTP server and an isolated app identifier. It verifies a modified feed fails signature validation and presses Install Update in its own test window once. It checks that the newer app launches and verifies its signature. The test does not replace the installed Blotch or use the publisher’s Keychain. Set `BLOTCH_UPDATE_SNAPSHOT=1` only for an optional screenshot of that test window.

## Public channel, after release approval

1. Use a persistent Developer ID Application identity, a stable public HTTPS appcast address, and a dedicated [Sparkle signing key](https://sparkle-project.org/documentation/). Keep the private key in the publisher’s Keychain and protect a backup. Supply the public key as `BLOTCH_PUBLIC_KEY`, the certificate name as `BLOTCH_IDENTITY`, and the appcast URL as `BLOTCH_FEED_URL`. Never put private credentials into this repository.
2. Run `make channel`. This builds `.build/channel/Blotch.app` with the Sparkle bridge, signs nested code before the host, and makes one signed DMG. Check the app bundle with `codesign --verify --deep --strict`. Follow [Apple's distribution instructions](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) to notarize the DMG and staple the ticket. Test a quarantined download on a clean Mac.
3. Set `BLOTCH_KEY_ACCOUNT` to the publisher's Sparkle Keychain account name. Set `BLOTCH_DOWNLOAD_URL` to the HTTPS directory where this version’s DMG will live, ending in a slash. Leave the finished, stapled disk image in `.build/channel/`. Run `sh tools/feed.sh` with no arguments. It checks the key, embeds the current notes and builds a signed [Sparkle appcast](https://sparkle-project.org/documentation/publishing/) in a fresh local release folder. Inspect the URL and the version. Changing the DMG after this step invalidates its signature.
4. Verify an update from the previous signed build before publishing. Upload the final DMG first and confirm its checksum. Publish the appcast at the fixed URL last. The appcast is a small metadata file, separate from the one downloadable installer. These scripts do not upload, push or submit anything.

The channel defaults to periodic checks. Users can switch these off or choose **Check for updates**. Only choosing **Install Update** consents to installing and relaunching. A postponed update still needs confirmation. Unsaved in-memory items, including clipboard history, end when the app quits.

## Moving from an earlier local preview

The first shared build uses the stable bundle ID dev.blotch.app. If an earlier private preview used a different identifier ending in .blotch, quit both versions. From the repository root, run `xcrun swift tools/import-preview.swift /path/to/old/Blotch.app` before starting the new app. The script copies missing preferences, including the local note and saved file references. Existing choices and the old profile are preserved. It prints counts only. The importer is optional and never runs in the app.

Check macOS permissions, login items and browser registration again. A change of bundle identity is a manual installation. Keep the new identifier consistent for future signed updates. A fork should choose its own identifiers and update the native messaging tests, service registration and update configuration before distribution.

## Third-party notices

- [Blood](https://github.com/anomalyco/blood) supplies the compiler and runtime. The app bundles its license, third-party notices and Unicode notice.
- [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) supplies the media adapter. Its license is included in the bundle.
- [Sparkle](https://sparkle-project.org/) is included only in channel builds. Keep its notices with the framework.
- The YouTube and Spotify marks identify media sources. The Blotch license does not grant rights to third-party marks, services, music or lyrics. Review the applicable terms before distribution.
