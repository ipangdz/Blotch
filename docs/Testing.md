# Testing Blotch

Run from the repository root after `make setup`. Tests use the macOS SDK, Swift, Node.js and Python 3. The app and the test driver are separate builds. Production builds omit the native test driver.

| What to check | Command |
| --- | --- |
| Distribution binary, signatures, licenses, versions and links | `make all && python3 tests/release.py` |
| Blood, Objective-C, shell syntax and JavaScript | `make check` |
| Offline playback routing, queue, media messages and browser extension | `make test` |
| First launch, Skip tour, glass previews, search, permissions and shortcuts | `make welcome preview settings shortcuts` |
| Navigation, detached windows, preferences, gestures and layout | `make probe features experience corners layout presentation contrast covers` |
| Activity fixtures, connected HID devices and opt-in agents | `make activities devices agents` |
| Local playback, browser messaging and the audio meter | `make offline host wave` |
| Player transitions and silent local video | `make song-motion video video-window` |
| CPU, memory and display callbacks | `make bench power` |
| One-click update with a disposable key and local server | `make update-test` |

The AppKit tests require a logged-in graphical session. They open temporary windows. Keep that display awake. The app under test uses an isolated profile. Paired launches share a test suite so window placement and settings can be checked across restarts. Screenshots go to `.build/evidence`. Never publish personal recordings, profiles, test logs or build output.

Install FFmpeg for the video and animation targets. The meter test emits a short calibration signal. The system-output test (`make wave-output`) can prompt for permission. Network tests such as `make catalog`, `make music-site` and `make player` are separate. Review them before running them. Local fixtures do not establish availability or playback rights for any online service.

## Before distributing a build

- Verify first launch, permissions, login items and updates on a clean Mac. Check VoiceOver and Reduce Motion with a person who uses them.
- Try a physical notch, external displays, screen lock, full-screen apps and multiple Spaces. Unplug and reconnect a display with detached windows open.
- Confirm low battery, charging, reconnect and recovery on each supported accessory. A simulated threshold and a device reporting a high charge cover different cases.
- Check signed-in browsers and the versions of each agent client you intend to support. Confirm that a cancelled, expired or disconnected request cannot approve an action.
- Test a signed update from an earlier signed build, including download quarantine and relaunch. Follow the [release checklist](Release.md).

The [roadmap](ROADMAP.md) lists remaining hardware and service checks.
