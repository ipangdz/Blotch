<p align="center"><img src="assets/Pixel.svg" width="72" height="72" alt=""></p>
<h1 align="center">Blotch</h1>
<p align="center">Music, files and quick notes at the top of your Mac.</p>

![Blotch opens from the island, plays a track, follows lyrics, takes notes, collects files and shows live alerts](docs/demo/tour.gif)

[Watch the tour as an MP4](docs/demo/tour.mp4) · 31 seconds · Silent

Blotch turns the MacBook notch into a small workspace. On a display without a notch, it floats as an island. Pick a shape and material for each display and pull a player, note or tray into its own window.

**Apple Silicon · macOS 15+ · Native Liquid Glass on macOS 26+ · Experimental**

## A quick tour

<table>
<tr>
<td width="50%" valign="top"><img src="docs/demo/music.gif" width="100%" alt="Search for Blood Signal, queue a result and play the song"><br><strong>Find a song</strong><br>Search YouTube Music or open a local track. Add another song to the queue as you listen.</td>
<td width="50%" valign="top"><img src="docs/demo/player.gif" width="100%" alt="The player expands to show lyrics and returns to the center"><br><strong>Pull up the lyrics</strong><br>Detach the player and drag it up to see timed lyrics. Shrink it back down without stopping the song.</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/demo/karaoke.gif" width="100%" alt="A small cover stays in place while three lines of lyrics scroll"><br><strong>Sing along</strong><br>Follow three lines in the island. The current line lights up as the words move past.</td>
<td width="50%" valign="top"><img src="docs/demo/notes.gif" width="100%" alt="Open Quick Notes from Widgets and type a set list"><br><strong>Write a quick note</strong><br>Open Quick Notes and start typing. Bring the same note back with a shortcut.</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/demo/tray.gif" width="100%" alt="Five items in the tray, then a folder and two more files arrive from Finder"><br><strong>Move files between apps</strong><br>Drop a folder or several files into the tray. Drag them out when you need them.</td>
<td width="50%" valign="top"><img src="docs/demo/clipboard.gif" width="100%" alt="Typing Friday narrows the list to two copied items"><br><strong>Find a recent copy</strong><br>Turn on Clipboard history to search copied text, links, images, files and colors.</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/demo/pomodoro.gif" width="100%" alt="A focus timer starts at 25 minutes and counts down"><br><strong>Start a focus session</strong><br>Pick a 25-minute session, take a short break or set your own timer.</td>
<td width="50%" valign="top"><img src="docs/demo/system.gif" width="100%" alt="Live CPU and memory readings alongside keyboard and mouse batteries"><br><strong>Check your Mac</strong><br>Watch CPU and memory use, check free space and see how much charge your devices have left.</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/demo/downloads.gif" width="100%" alt="Three downloads progress and a completion alert appears for Artwork.zip"><br><strong>Track downloads</strong><br>See which files are arriving and open a finished download from the island.</td>
<td width="50%" valign="top"><img src="docs/demo/battery.gif" width="100%" alt="Battery warnings at 20 and 10 percent, a mouse at 9 percent, charging and full"><br><strong>Catch a low battery</strong><br>See when your Mac or a connected device needs power. Follow charging through to full.</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/demo/activities.gif" width="100%" alt="Ten brief alerts including a low mouse battery and a Mac at 10 percent"><br><strong>See what changed</strong><br>Choose the alerts you want for volume, brightness, connections, timers and more.</td>
<td width="50%" valign="top"><img src="docs/demo/glass.gif" width="100%" alt="The island adjusts its contrast on light and dark desktops"><br><strong>Choose a finish</strong><br>Try Black, Liquid Glass or Clear Glass. Adapt to the desktop or keep the panel dark.</td>
</tr>
</table>

These demos use Blotch’s native views, scripted gestures and sample data. [Read the guide](docs/Guide.md) or [see how the live audio meter works](docs/WAVEFORM.md).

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
