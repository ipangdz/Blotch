# Blotch audio meter

![Compact Notch playing a local test signal](screens/wave-motion.gif)

In **Settings → Appearance → Waveform width**, choose Short, Medium or Long. The tour and the settings cards preview the new width immediately with a fixed, nonmusical sample. The real panel uses only live measurements.

| Width | Meter | Stationary bars | Extra title space |
| --- | --- | --- | --- |
| Short | 22 pt | 5 | 24 pt |
| Medium (new profile) | 34 pt | 7 | 12 pt |
| Long (existing profile) | 46 pt | 9 | 0 pt |

The compact panel keeps its width. On a MacBook with a camera cutout, the panel extends farther left so the longer title stays clear of the camera. Activities still take priority. The meter disappears when playback is silent or samples are missing. Pausing displays a steady pause symbol. The silent preview above captures the panel during a synthetic, nonmusical level test.

| Appearance | Dynamic Island | Notch |
| --- | --- | --- |
| Bars, the default | ![Bars](screens/bars-island.png) | ![Bars](screens/bars-notch.png) |
| Dense | ![Dense](screens/dense-island.png) | ![Dense](screens/dense-notch.png) |
| Contour | ![Contour](screens/contour-island.png) | ![Contour](screens/contour-notch.png) |

Choose a style in **Settings → Appearance → Waveform**. All three use the same data. The 168 bands range from 20 Hz to 15 kHz. Each update analyzes two overlapping 33 ms blocks to separate nearby bass frequencies. At Long, the first two bars meet near 50 Hz. The meter attenuates sub-bass before converting the signal to decibels. Removing the previous fixed height adjustment lets any of the first three bars lead. Faster decay shows gaps between transients. Dense uses all 168 bands. Contour groups them into 48 points. The display updates about 30 times per second. The output audio is unchanged. For other apps, a separate display curve gives more height to quiet signals while retaining the same silence threshold, physical scale and peak limit.

Local playback uses the player's PCM samples before the device volume control. For other apps, **Connections → Mac audio waveform** uses the Mac output mix with permission. Concurrent apps can contribute to the signal. No captured audio is saved. Expanding the panel releases its meter when no other display needs it.

## Checks

[make wave](../Makefile) feeds the local player a [short test signal](../tests/meter.py). The [pixel checks](../tests/wave.swift) compare both panel shapes on the same sample.

| Input | Measured response |
| --- | --- |
| [30 Hz](screens/wave-low30.png) | Bar 1 led at 13 pt |
| [63 Hz](screens/wave-low63.png) | Bar 2 led at 15 pt |
| [100 Hz](screens/wave-bass.png) | Bar 3 led at 17 pt |
| [Quiet 320 Hz](screens/wave-quiet.png) | Bar 4 reached 6 pt |
| [Louder 320 Hz](screens/wave-strong.png) | Bar 4 reached 16 pt |
| [Held tone](screens/wave-held.png) | The peak stayed in place |
| [4,800 Hz](screens/wave-high.png) | The peak moved to the right |
| [Silence](screens/wave-silent.png) | Zero red pixels in the meter area for all three styles in both shapes |
| [Pause](screens/wave-paused.png) | Two steady strokes in both shapes |

The local level test and the system-output check are separate. The local test passed. The live app still needs the macOS audio permission for this build before the output check can report bar heights. See [build checks](Testing.md).
