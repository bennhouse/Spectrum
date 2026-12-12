# Changelog

## 1.1

- **Lossless check**: a badge above the spectrogram says whether the spectrum reaches the top of the band or stops at an encoder's cut-off (with the bitrate that cut-off is typical of), and flags lossless files made from a lossy one, and high-sample-rate files converted up from 44.1/48 kHz. A hint from the spectrum, not proof.
- **Peak and clipping**: a badge with the highest sample in dBFS and the clipped stretches (3 or more samples in a row at full scale); each one is marked in red above the spectrogram.
- **Readout under the pointer**: time, frequency and level (dB) where the mouse is.
- **Zoom**: drag over the spectrogram, across for time, up or down for frequency, diagonally for both; the stretch is recomputed at full detail from the samples in memory. Esc (with no cursor) zooms out a step, ⌘0 shows the whole file.
- **Logarithmic frequency scale** (⌘L, also in Settings), for bass and voice.
- **Playback**: Play in the bar (or Space) plays from the cursor, or from the start; a click on the spectrogram places the cursor, a double click plays from there, Esc stops and removes the cursor.
- **Batch analysis** (⇧⌘O, or several files or a folder in Open or dropped on the window): a table with format, lossless check, peak and clips of every file; double-click a row to open it.
- Studio Matte, like the suite's other pro tools: always dark, neutral greys, no system blue. A 40 pt bar takes the title bar's place (Open, Save, Help); Help and Settings in the same style, with neutral menus and steppers.
- The saved PNG and `--render` use the same fixed greys as the window, whatever the system appearance.
- Dark icon (the suite's variant for pro tools).
- New icon, redrawn with the rest of the suite from one shared design (same glass parts, light, shadows and safe area on every icon).
- No scroll bars in lists (with "Always show" they took space and changed the lists' width).
- The file's properties (codec, kbps, Hz, channel, W, F) have room for two lines, kept even when no file is open, so the layout doesn't move and nothing is cut. A line breaks only after a comma, never inside a property.

## 1.0

First release: Spek 0.8.5 rewritten as a native macOS app.

- Same layout, keys (c s f w l u p), analysis, window functions and palettes as Spek; the keys are also in the Spectrogram menu, and their values in Settings, remembered between launches.
- macOS window with unified toolbar (Open, Save, Help), light and dark mode, system fonts, rounded spectrogram frame; one column per pixel on Retina screens.
- Parallel decoding with a minimal bundled FFmpeg, FFTs with Accelerate, decoded samples kept in memory: a 5-minute file in about 0.15 s, and key presses or resizes recompute without decoding again.
- No update check, nothing goes online.
