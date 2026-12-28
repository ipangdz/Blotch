<p align="center"><img src="assets/Pixel.svg" width="72" height="72" alt=""></p>
<h1 align="center">Blotch</h1>
<p align="center">Music, files and quick notes at the top of your Mac.</p>

![Blotch opening from a compact island, searching for a song, showing synced lyrics, editing a note, collecting files and adapting to a bright desktop](docs/demo/tour.gif)

Blotch turns the MacBook notch into a small workspace. On a display without a notch, it floats as an island. Pick a shape and material for each display and pull a player, note or tray into its own window.

**Apple Silicon · macOS 15+ · Native Liquid Glass on macOS 26+ · Experimental**

## A quick tour

<table>
<tr>
<td width="50%" valign="top"><img src="docs/demo/music.gif" width="100%" alt="Search for Blood Signal, save a result and start playback"><br><strong>Find a song</strong><br>Search YouTube Music or open local audio. Queue another track without leaving the panel.</td>
<td width="50%" valign="top"><img src="docs/demo/player.gif" width="100%" alt="Pull the player open and follow highlighted lines"><br><strong>Keep the player open</strong><br>Detach it, pull up the cover and follow timed lyrics. Your browser can play something else.</td>
</tr>
<tr>
<td valign="top"><img src="docs/demo/notes.gif" width="100%" alt="Open Quick Notes and type a set list"><br><strong>Write a quick note</strong><br>Start typing as soon as the editor opens. Use a shortcut to bring it back.</td>
<td valign="top"><img src="docs/demo/tray.gif" width="100%" alt="Drop a file and a text selection into the tray"><br><strong>Move things between apps</strong><br>Drop files, links and text in the tray. Drag them out when you need them.</td>
</tr>
<tr>
<td valign="top"><img src="docs/demo/activities.gif" width="100%" alt="Volume changes, Caps Lock turns on and the battery reaches full charge"><br><strong>See what changed</strong><br>Choose alerts for volume, Caps Lock, battery levels, timers and more.</td>
<td valign="top"><img src="docs/demo/glass.gif" width="100%" alt="The glass panel changes contrast over light and dark desktops"><br><strong>Make it yours</strong><br>Try Black, Liquid Glass or Clear Glass. Use adaptive contrast or keep the panel dark.</td>
</tr>
</table>

The silent demos use Blotch’s native views, scripted gestures and fictional media. [Read the guide](docs/Guide.md) or [see how the live audio meter works](docs/WAVEFORM.md).

## Build on a Mac

Use Apple Silicon, Xcode with the macOS 26 SDK or newer, Git and CMake. Run these commands from the repository root.

```sh
make setup
make all
open dist/Blotch.app
```

Hover at the top center of a display. Choose **… → Settings** to replay the tour, change shortcuts or review permissions. For [tests](docs/Testing.md) install Node.js and Python 3. For a local disk image see [packaging and updates](docs/Release.md).

## How it works

[Blood](https://github.com/anomalyco/blood) defines the layout, navigation and interaction rules. Objective-C connects them to AppKit. Local audio uses AVFoundation. In-app YouTube playback uses the system WebKit framework. The [setup script](tools/setup.sh) pins Blood and [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter).

Clipboard history and the [experimental agent connection](assets/Agents.txt) are off by default. Notes and preferences stay on your Mac. Online searches, artwork, lyrics and playback can contact third parties. See [connections and access](docs/Guide.md#music) before enabling them.

**Use at your own risk.** This is an experimental build. Some media and appearance features depend on private macOS APIs. System and website updates can break them. Keep copies of important files and notes.

## License

Original Blotch code is [MIT licensed](LICENSE) © 2026 Blotch contributors. Dependencies and service marks belong to their respective owners. See [third-party notices](docs/Release.md#third-party-notices).
