# Blotch roadmap

## 0.6 · First launch and packaging

- Set the display mode, glass contrast, meter width and optional features during setup.
- Keep update checks out of local builds. Test installation and relaunch with a local signed feed.
- Ship the test driver separately from the app. See [testing](Testing.md) for the commands and remaining checks.

## 0.5 · Playback preview

- Play songs in the existing panel and keep listening while it collapses. Use Blotch Media to control existing browser tabs.
- Switch between sources, swipe between pages, choose the expanded cover and adjust timed lyrics per track.
- Keep smaller pages open while the pointer moves from the previous page. Swipe right to go back.
- Keep the Music query across tabs and ignore duplicate WebKit reports from in-panel playback.
- Check the gestures on physical hardware and test extension playback in a signed-in browser before distribution.

## 0.4 · Local preview

1. Compact notch and island, per-display materials, accessible contrast, drag-out player, borderless notes and one-row Tray.
2. Native search, session queue, favorites, artist and album bookmarks, public song mixes, local audio, opt-in online lyrics and a visible YouTube frame on demand.
3. Opt-in hooks for approval prompts, a separate question tool over local MCP and per-source activity settings.
4. Isolated app checks and M2 measurements. See [QA](Testing.md) for hardware and service limits.

## Before a public release

- Test on a physical MacBook notch, with a second display attached and removed, a charging battery and different Bluetooth accessories. Verify the first-run permissions on a clean Mac.
- Validate hook schemas on the specific client versions to be supported. Check concurrent approvals, revoked access and a locked desktop with test accounts.
- Test music availability by region, ads, age restrictions, queue behavior across redirects, online lyric matching, failure states and accessibility. Keep retries and playback errors inside Blotch.
- Test recording start, clean stop, disk-full handling and recovery using a dedicated display with test content. Verify VPN and accessory events against multiple device vendors.
- Review distribution terms for bundled components, service marks, catalog and lyric APIs. Review the repository history for local paths and older screenshots. Keep the MIT notice with the code. Sign and notarize before distributing the app.

## Boundaries

The experimental build supports local hooks and explicit MCP requests. It does not inspect an agent's private history or take over its user interface. The catalog does not import account libraries. App removal alerts watch folder changes without uninstall privileges. Device and connectivity indicators only present signals available to this process.
