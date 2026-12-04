# Changelog

All notable changes to Tapline are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow
[Semantic Versioning](https://semver.org/).

The release workflow publishes the section of the tagged version as the
GitHub release notes, so write entries for users.

## [Unreleased]

## [0.9.1] - 2026-12-04

### Fixed
- **Intel Macs again**: 0.8.0 and 0.9.0 came out for Apple Silicon only, because the build had quietly stopped including Intel. The download is one app for both again, the Audio Unit included, and Intel Macs on 0.7.0 are offered this update, with everything since: loudness compensation, hearing protection, the hearing test, presets on all your Macs, the blind test, the room acoustics card, the subwoofer check and the convolution filter.

## [0.9.0] - 2026-12-04

### Added
- **Convolution Filter** (Effects): play everything through your own FIR filter from a WAV file, such as a room or headphone correction made in REW, rePhase, DRC-FIR, Acourate or AutoEq, the way Equalizer APO's convolver does on Windows. Import one mono file (the same filter on both channels), one stereo file (left and right), or two mono files named like "Room L" and "Room R". PCM and float WAV files at any sample rate work: Tapline resamples the filter to the output's rate, up to 131,072 taps (2.7 s at 48 kHz). The filter comes after the EQ and plays whether or not the EQ is on; switching it or changing filters crossfades. The card shows its latency (the filter's own delay plus 5 ms) and says when the filter boosts, so you can leave headroom. It is chosen per device, saved in presets with **Include effects**, and stays off on surround speaker layouts. Not in the Audio Unit or on Windows yet.

## [0.8.0] - 2026-12-01

**This version runs on Macs with Apple Silicon only.** Intel Macs keep 0.7.0 and are not offered this update.

### Added
- **Loudness compensation** (Effects): at low volume the ear hears less bass and a little less treble. Tapline now adds them back as you turn down, following the ISO 226:2023 equal-loudness contours, with up to +12 dB of bass and a gentle treble lift. Set **Reference** once to how loud the output plays at full volume (80 phon is a loud, studio-like level); the compensation is neutral there and grows as you turn the volume down. Tapline follows the output's volume in macOS; for a DAC whose volume is on its own knob (an RME ADI-2, for example), macOS cannot see the level, so set the **Listening level** by hand instead. Tapline switches to the manual level by itself when the output has no volume control. Volume changes glide in smoothly, and the compensation takes off as much level as it adds bass, on top of what the preamp already leaves, so it never clips. It is saved per device.
- **Hearing protection** (Effects): an estimate of how loud your headphones play, in dB(A), from the digital level and a calibration you set once per output. Enter the headphones' sensitivity and the output's voltage, or play a 1 kHz tone and type in what a phone's SPL meter shows (rough, ±5 dB). Tapline counts the day's noise dose against 85 dB(A) for 8 hours, the WHO/NIOSH guideline, in the card and the menu bar panel. The dose resets at midnight. With a calibration, a **level ceiling** (100 dB SPL by default) has the limiter catch sudden loud sound within milliseconds. An optional guard slowly turns the volume down while the average over a minute stays too loud. Without a calibration Tapline says so and protects nothing it cannot estimate. With a volume knob on the device, the estimate only holds at the knob position you calibrated with. This is an estimate, not a measurement and not a medical device.
- **Treble guard** (Effects → Hearing Protection): ducks the 2–12 kHz band, where the ear is most easily hurt, when it suddenly jumps far above the music around it (a squeal, feedback, a glitch). It also ducks the band when a single steady tone takes it over. It needs no calibration, so it also works with a volume knob, and it leaves ordinary bright music alone. It has Low, Medium and High sensitivity and an optional absolute cap. For headphones: it stays off on a multichannel speaker layout.
- **Notifications** when a hearing guard steps in, with the app that played it when Tapline can tell. There is at most one per kind every 30 seconds, and repeats are counted. Each kind can be switched off. If macOS does not allow Tapline's notifications, they show in the menu bar panel instead.
- **Presets on all your Macs**: turn on **Settings → Presets Folder → Keep presets in a folder** to keep each preset as a file in iCloud Drive (in a Tapline folder), or in any folder you choose, such as Dropbox. Use the same folder on your other Macs and the presets you save, rename or delete on one show up on the others. Your current presets are copied into the folder, and stay on this Mac if you turn the option off again. If a preset was changed on two Macs at once, the later change wins and the other is kept as a "(conflict)" copy, so nothing is lost. "Reset Everything" leaves the folder alone.
- **Hearing test and personal compensation** (Assistant page): a short test on your headphones plays soft beeping tones from 125 Hz to 8 kHz, one ear at a time, and finds how quiet each one can get before you stop hearing it. The result compares your two ears and the frequencies with each other. From it Tapline suggests a gentle compensation EQ that only evens out the difference between your ears and fills narrow dips halfway, with at most +6 dB, as separate left and right bands. Add it to your current EQ (for instance on top of your headphone correction) or save it as a preset. Turn the volume down before you start: Tapline plays a sample tone to set it with. This is not a medical hearing test: without calibrated headphones the result is relative, and only meant for fine-tuning your EQ.
- **Shortcuts and Siri**: Tapline's actions are now in the Shortcuts app: turn the EQ or all of Tapline on or off, apply a preset, get the current preset, set the output gain, and switch room correction, crossfeed, Virtual Speakers or Listen as. Use them in automations, for example "When Logic Pro opens, turn the EQ off", or ask Siri "Turn off Tapline EQ" or "Apply Warm in Tapline". They act on the running Tapline and the current output.
- **Blind test (ABX)**: check whether you can really hear the difference between two EQ settings. Click the new button next to **A/B** on the EQ page and pick what to compare: your current EQ, the EQ switched off, the other A/B slot or any preset. On each trial X is A or B at random; switch between A, B and X while your music plays, then answer "X is A" or "X is B". Both are played at the same loudness, so a level difference cannot give X away. After 10 trials (or 5 to 25) Tapline shows your score, the chance of doing that well by guessing, and whether you can hear it (less than a 1 in 20 chance by luck). Your EQ settings stay as they were.
- **Check the ADI-2's correction**: on the Room page with **RME ADI-2 DAC** chosen, **Save for Checking** keeps the measurement and the result the correction should give. Load the preset into the ADI-2, switch its EQ on and measure again: the chart shows the saved room, the predicted result and what the room measures now, and says how far it is off the prediction. The saved measurement is kept until you clear it, so you can check on another day.
- **Bass decay and reverberation time**: the Room page's new **Room Acoustics** card shows how the bass dies away after the sound stops (a waterfall from 20 to 300 Hz), lists the resonances that ring much longer than the rest of the room, such as "47 Hz rings 510 ms, much longer than the room's 285 ms", and gives the reverberation time (RT60 from T30 or T20) per octave from 63 Hz to 4 kHz. Bass that rings on blurs low notes and pedalled passages; EQ lowers its peak but not how long it rings, so the card says when placement or bass traps are the fix.
- **Early reflections**: the same card finds the strongest reflections in the first 20 ms after the direct sound, with their delay, their level and how much farther they travel. Those within 10 dB of the direct sound are flagged as worth treating, with the kind of surface they likely come from: the desk, a side wall, the floor or ceiling, or the wall behind.
- **Subwoofer check**: measure the subwoofer alone, the speakers alone and both together without moving the microphone. Tapline shows whether they add up or cancel around the crossover, how much later the subwoofer arrives, and suggests a polarity flip, a delay or a phase setting, with the result it predicts.

### Improved
- **Room correction on the RME ADI-2 DAC** now also uses the DAC's Bass shelf, as the ADI-2's "7-band" EQ does, on top of its five bands. A broad bass hump, such as speakers standing near a wall, is taken out with the shelf, so all five bands are left for the room's resonances. With left and right corrected separately (Dual EQ), both channels share the one Bass setting the ADI-2 has, and each keeps its own five bands. The preset loads the shelf with the EQ, so turning the DAC's Bass knob afterwards changes the correction.

## [0.7.0] - 2026-11-03

### Added
- **Automatic updates**: Tapline now checks for a new version once a day and shows what changed, then downloads, installs and restarts when you choose **Install Update**. Your settings, presets and the audio permission are kept. Check now with **Check for Updates…** in the Tapline menu or the ↻ button in the menu bar panel; switch the daily check off in **Settings → Updates**. Updates are signed, and Tapline only installs ones signed with its own key. This version still has to be installed by hand; the ones after it arrive by themselves.

## [0.6.2] - 2026-11-01

### Fixed
- **Long preset names in the menu bar panel**: choosing a preset with a long name, such as an EQ from an online measurement database, made the panel too wide and cut its contents off. Long names now end in "…", and hovering over the preset button shows the full name.

## [0.6.1] - 2026-10-25

### Fixed
- **Crash with AirPods and other Bluetooth headsets in call mode**: Tapline quit as soon as the spectrum analyzer showed while the output ran below 40 kHz, for example AirPods at 16 or 24 kHz while an app uses their microphone. The analyzer now works at any sample rate and leaves the range above the device's limit (half its sample rate) empty.

## [0.6.0] - 2026-10-15

### Added
- **macOS 15 Sequoia and Intel Macs**: Tapline now runs on macOS 15 or later, on Apple Silicon and on Intel. The download is one app for both. On macOS 15, an app with its own mixer settings (Mixer page) that starts a new process or relaunches plays with your general settings instead of its own for a moment, until Tapline picks the new process up; macOS 26 follows such apps by itself.

### Fixed
- **Settings → Filter Phase** shows the low-latency / high-precision choice only while linear phase is on. With minimum phase it was greyed out but still looked selected.

## [0.5.0] - 2026-10-13

### Added
- **Listen As** on the Assistant page: hear how your music would sound on other playback devices, through your own headphones, like Sonarworks SoundID's Translation Check. Pick headphones or earbuds from squig.link (AirPods, EarPods, Galaxy Buds…) and Tapline fits an EQ from the target your headphone correction aims at to that device: the raw difference when both were measured in the same database, else through each database's own target so the measurement rigs cancel. Or pick one of five built-in speakers: phone, laptop, TV, small Bluetooth speaker and car, approximations with their channel handling (mono, narrow stereo). It plays on top of your EQ without changing it, switching is level-matched, and it is never saved in presets. Switch it on the card, in the menu bar panel or with ⌃⌥⌘L; Tapline remembers the last device and starts with it off.
- **Linear-phase EQ**: **⋯ → Filter Phase** on the Equalizer page, or **Settings → Filter Phase**, for each output device. Minimum phase, the default, plays without latency as before. Linear phase plays the same curve (bands, tone controls and preamp) as a filter without any phase shift, like the linear-phase modes of SoundID Reference, in two lengths: **low latency** (176 ms at 48 kHz, the default), exact for headphone and speaker corrections, and **high precision** (704 ms), which also resolves narrow bass bands below 45 Hz. The latency shows next to the EQ switch; video may lose lip sync. While you drag a band the filter is recomputed in the background and crossfaded in. The bypass plays the original just as late, so switching neither jumps in time nor comb-filters. Room correction and its measurements are unaffected.

- **Surround and Dolby Atmos speakers** (5.1, 7.1 and up to 9.1.6, for example 7.1.4): Tapline now processes every channel of a multichannel speaker layout, like Sonarworks SoundID Reference's multichannel calibration. On such an output the Room page shows the speaker layout, checks the wiring (pink noise on each speaker in turn), measures every speaker at several positions, reports each one's level, distance and polarity, and fits a correction for each speaker with the trims and delays that line them up at your seat. Surrounds and heights get their own **Correct below** (300 Hz); the LFE channel is corrected below 120 Hz and never boosted above it. **Copy Filters as Text** gives Equalizer APO sections per channel (`Channel:`, `Preamp:`, `Delay:`). Tapline reads the layout from macOS (Audio MIDI Setup › Configure Speakers, or the receiver over HDMI), and Apple Music's Dolby Atmos, which macOS renders to that layout, is processed like any other sound.
- **Effects › Speakers** on a multichannel output: play the EQ on every speaker or on the front pair only, and switch the speaker correction off and on. Balance, width, mono and swap act on the front left and right; crossfeed, Virtual Speakers and Listen As are for headphones and stay off there.
- **Tapline in Logic Pro**: an Audio Unit (AUv3) for Logic Pro, GarageBand and other hosts, like SoundID Reference's plugin. Put it on the Stereo Out and pick any Tapline preset, your headphone corrections included, or import a ParametricEQ.txt, with **Strength** (0–100 %, like dry/wet), the level-matched EQ bypass, **Listen as**, **Virtual Speakers** and both linear-phase lengths. It reports its latency, so the host keeps the other tracks in time, its settings can be automated, and the project keeps the whole setup, the curve included. Open Tapline once so that macOS registers the plugin; if Logic doesn't list it, rescan it in Logic's Plug-in Manager.

## [0.4.0] - 2026-10-13

### Added
- **Virtual Speakers** on the Effects page: on headphones, the music plays from a pair of speakers in front of you instead of inside your head, like Sonarworks SoundID Virtual Monitoring. Two built-in sets from the SADIE II database (Neumann KU100 dummy head): a treated studio room, and anechoic. Import your own: HeSuVi files, Impulcifer's measurements of your own ears, 4-channel files or two stereo files. Saved per device and in presets with **Include effects**. It replaces crossfeed and adds 5 ms of latency while it is on.
- **Strength** in Assistant → Headphone Correction, 0–100 %, like a Dry/Wet control: apply only part of a correction. For squig.link measurements and your own measurement, the EQ is fitted to a curve that far between the headphones and the target, so it stays accurate; the green line and *Deviation* show the result. AutoEQ presets scale each band's gain.
- **Settings → EQ Bypass → Match loudness when bypassing** (on by default).

### Changed
- Switching the EQ off (EQ switch, ⌘B, ⌃⌥⌘B, menu bar) is now level-matched: the original plays at the loudness of the EQ instead of a few dB louder, because a correction's preamp makes it quieter and louder tends to sound better. The gain is the EQ's loudness change on pink noise, weighted like a LUFS meter, and is never a boost. It shows next to the EQ switch while the EQ is off.
- Switching the EQ on or off crossfades over a few milliseconds instead of cutting, so it no longer clicks.

### Fixed
- The controls at the top right of the Equalizer page (input spectrum, range, more) keep their size while you edit the EQ. On a narrow window they were squeezed whenever the preset name changed, for example from a preset's name to "Custom".

## [0.3.2] - 2026-10-12

### Changed
- Releases are signed with Tapline's own certificate instead of a new ad-hoc signature for every build, so macOS keeps Tapline's audio and microphone permissions across updates. Updating to the first signed release asks for them once more. It is still not notarized: the first launch still needs **Open Anyway**.
- Tapline uses less energy while only its menu bar icon is showing, or its window is minimized or covered. It then checks the audio 4 times a second instead of 30, and the spectrum analyzer pauses.

## [0.3.1] - 2026-10-12

### Fixed
- Room correction's **Check Level** and **Measure** no longer crash Tapline as they start (seen on macOS 27.2): the microphone is recorded in the format it actually runs at.
- When the audio devices for a room measurement cannot start, Room correction shows why instead of crashing Tapline.

## [0.3.0] - 2026-10-12

### Added
- Room correction guides the measurement: a map shows where to put the microphone next (your listening spot, then about 20 cm to each side, in front and behind) and how many positions are done, with a note once there are enough to correct.
- While measuring, Room correction shows which speaker is playing, the seconds left and the microphone level.
- Each room measurement is marked **Good**, **Fair** or **Measure again**: clipped, noisy, or clearly unlike the other positions.
- The room chart shows how much the positions disagree (a band of one standard deviation), and each position's curve with **Positions**.
- A warning when the output or the input of a room measurement is a virtual device: software behind it, such as SoundID Reference, would end up in the measurement.

### Changed
- Room correction's **Correct below** now goes up to 20 kHz, on a log scale, so the EQ can also even out a crossover or tweeter problem. The default stays 500 Hz, which corrects only the room's bass.

### Fixed
- Room correction's **Check Level** and **Measure** no longer crash on macOS 27.

## [0.2.3] - 2026-10-11

### Fixed
- Room correction's **Check Level** judges the loudest moment of the test noise. It used to read the silence after the noise and almost always said the level was too quiet.

## [0.2.2] - 2026-10-11

### Changed
- Releases are now a disk image (`.dmg`) instead of a zip: open it and drag Tapline onto the Applications shortcut.

### Fixed
- Your EQ profiles, presets and app volumes are no longer wiped when part of them cannot be read, for example after going back to an older version. Whatever can't be read is kept as it is, and changes made just before quitting are saved.
- The feedback guard no longer switches processing off because of loud settings (output gain, manual preamp, app volume above 100 %). It now reacts only to sound far above full scale, and processing comes back on at the next launch.
- Your Mac can idle-sleep again while Tapline is running.
- Invalid numbers (NaN, infinity) can no longer reach your speakers: Tapline silences them and recovers on its own. Imported EQ files with such values are skipped, and preamp values are limited to the range of the Preamp knob.
- Opening a different version of Tapline (for example after an update) replaces the running copy instead of quietly quitting. Opening the same version again shows its window, even when it was hidden in the menu bar.
- Typing in the squig.link search no longer makes the window stutter.
- Room measurements are correct when the speakers and the microphone run at different sample rates (for example a 44.1 kHz interface and a 48 kHz measurement microphone).
- `scripts/release.sh` accepts a final release after its pre-releases (0.3.0 after 0.3.0-beta.1).

## [0.2.1] - 2026-10-10

### Changed
- ⌘Q now hides Tapline to the menu bar: the window closes and the Dock icon goes away, while audio processing keeps running. Quit completely with ⌥⌘Q or the power button in the menu bar panel.

## [0.2.0] - 2026-10-10

### Added
- Room correction: measure your speakers with a microphone (sine sweeps, several positions averaged, microphone calibration files) and fit an EQ that cuts room resonances below a chosen frequency, with flat or room-curve targets. Boosts stop at the speakers' low-frequency limit.
- **Left & right** measurements: each speaker separately in one run, with timing clicks that cancel the clock drift between the playing and the recording interface.
- Setup check: polarity, left/right balance and distance, subwoofer level, boomy lower bass, desk bounce, treble trend, room resonances and cancellation dips, with the speaker switches to try (Genelec Bass Tilt, Desktop Control, Treble Tilt).
- Separate left and right corrections. EQ bands can now apply to the left or right channel only, on the EQ page too.
- RME ADI-2 DAC: fit the room correction to its five-band EQ (Dual EQ for separate channels) and export an `.adieqpr` preset for ADI-2 Remote. Import & Export also reads ADI-2 presets and exports any EQ to one (shelves become Bass and Treble).
- `Channel: L` / `Channel: R` lines in Equalizer APO text are read and written.

### Changed
- When drift compensation is needed (USB, built-in and other wired outputs), the HAL now uses its highest-quality converter.

### Fixed
- Install instructions: on macOS 15 and later, unnotarized apps are allowed with **Open Anyway** in System Settings → Privacy & Security, not by right-clicking.

## [0.1.1] - 2026-10-10

### Added
- Builds and releases are produced by GitHub Actions; every push is built with Xcode 26 and Xcode 27.
- `scripts/release.sh` bumps the version, updates this changelog and tags the release.
- The About section shows the build number.

### Changed
- Tapline now taps the output device's own stream instead of a system-wide stereo mixdown, so captured audio runs on the device's clock and only contains audio headed for that device.
- Drift compensation is chosen per device: off for Bluetooth and virtual outputs, on for USB, built-in and other wired outputs.
- Channels other than the stereo pair are passed through on multichannel interfaces.
- Tap updates use the Core Audio C API, so the project builds with the Xcode 26 SDK.

### Fixed
- Distorted sustained notes, occasional crackles, pitch jumps and silence after changing tracks on AirPods and other Bluetooth headphones.

## [0.1.0] - 2026-10-10

First public beta.

### Added
- System-wide parametric EQ (up to 24 bands) with a live spectrum analyzer, draggable bands, A/B comparison, undo/redo and automatic preamp.
- A separate EQ profile for every output device, switched automatically.
- Headphone correction from AutoEQ presets, squig.link measurements (EQ fitted on the fly) or your own measurement file, with bass, tilt and "keep my bass" options.
- Quick Tone controls and the Sound Assistant.
- Per-app volume, mute and bypass.
- Limiter, output gain, balance, stereo width, mono, channel swap and headphone crossfeed.
- Output/input device and sample-rate switching, menu bar panel, global shortcuts.
- Presets that can include effects.
- English and Simplified Chinese.

### Fixed
- Sustained notes no longer wobble on Bluetooth outputs such as AirPods.

[Unreleased]: https://github.com/belugaming/tapline/compare/v0.9.1...HEAD
[0.9.1]: https://github.com/belugaming/tapline/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/belugaming/tapline/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/belugaming/tapline/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/belugaming/tapline/compare/v0.6.2...v0.7.0
[0.6.2]: https://github.com/belugaming/tapline/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/belugaming/tapline/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/belugaming/tapline/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/belugaming/tapline/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/belugaming/tapline/compare/v0.3.2...v0.4.0
[0.3.2]: https://github.com/belugaming/tapline/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/belugaming/tapline/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/belugaming/tapline/compare/v0.2.3...v0.3.0
[0.2.3]: https://github.com/belugaming/tapline/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/belugaming/tapline/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/belugaming/tapline/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/belugaming/tapline/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/belugaming/tapline/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/belugaming/tapline/releases/tag/v0.1.0
