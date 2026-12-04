# Tapline for Windows changelog

## Unreleased

## 0.9.1

Brings over the convolution filter of Tapline 0.9.0 for macOS. The other macOS features since 0.5.0 (loudness compensation, hearing protection, the hearing test, presets on all your computers, the blind test, the room acoustics card, the subwoofer check) are not in the Windows version yet.

- **Convolution Filter** on the Effects page: play everything through your own FIR filter from a WAV file, such as a room or headphone correction made in REW, rePhase, DRC-FIR, Acourate or AutoEq. Import one mono file (the same filter on both channels), one stereo file (left and right), or two mono files named like "Room L" and "Room R", at any sample rate: Tapline converts the filter to the output's rate (up to 131,072 taps, 2.7 s at 48 kHz) and plays it on Equalizer APO's convolver, after the EQ, whether or not the EQ is on. The card shows its latency and how much it boosts: Equalizer APO has no limiter, so lower **Output Gain** by as much. Chosen per device, saved in presets with **Include effects**, and off on surround speaker layouts. Equalizer APO starts its convolver afresh whenever its configuration changes, so with a long linear-phase filter the sound pauses briefly after each change.

## 0.5.0

Brings over Listen As, the linear-phase EQ and surround speaker calibration of Tapline 0.5.0 for macOS. The low-latency linear-phase mode and the Audio Unit plugin are macOS only.

- **Surround and Dolby Atmos speakers** (5.1, 7.1, 5.1.4, 7.1.4 …): on a surround output, Room correction calibrates every speaker. Check the wiring (pink noise on each speaker in turn, or click one on the speaker map), measure all speakers in one run at a few positions, and see each speaker's level, distance and polarity against the front left, with advice on what to fix at the receiver. Apply a room correction per speaker, with trims that level-match the speakers and delays that time-align them at your seat, or copy it as Equalizer APO text.
- Tapline reads each output's speaker setup from Windows and processes a surround output speaker by speaker. The EQ plays on every speaker (or on the front left and right only, in Effects › Speakers), but never boosts above 120 Hz on the subwoofer (LFE) channel; width, balance and channel swap act on the front pair, and the headphone effects (crossfeed, Virtual Speakers, Listen As) stay off. Audio interfaces that report no speaker positions, and stereo outputs, work exactly as before.
- **Listen As** on the Assistant page: hear your music as other headphones and earbuds (fitted from squig.link measurements) or everyday speakers (phone, laptop, TV, small Bluetooth speaker, car; approximations) would play it, through your own headphones. Its filters follow your EQ in Equalizer APO's configuration, on the current output only, and are never saved in presets. Switch it on the card, in the tray panel or with Ctrl+Alt+Shift+L. Equalizer APO has no limiter, so where the device would boost above what your EQ reaches, the simulation plays that much quieter than level-matched; the card says by how much.
- **Linear-phase EQ**: **⋯ → Filter Phase** on the Equalizer page, or **Settings → Filter Phase**, for each output device, as on the Mac. Tapline writes the curve as one filter per channel (a WAV file next to Equalizer APO's configuration) and Equalizer APO's convolver plays it instead of the biquads: no phase shift, but 683 ms of latency at 48 kHz, shown next to the EQ switch. Equalizer APO starts its convolver afresh whenever its configuration changes, so in linear phase the sound pauses for that long after each change; Tapline writes a new curve half a second after you stop adjusting. The bypass is delayed just as much, so switching does not jump in time.
- Tapline no longer rewrites Equalizer APO's configuration when nothing in it changed, which saves Equalizer APO a reload.

## 0.4.0

Tapline for Windows is out of beta. From this release on it comes out together with Tapline for macOS and has the same version number, so it jumps from 0.1.0-beta.3 to 0.4.0. It brings over the correction strength, level-matched bypass and Virtual Speakers of Tapline 0.4.0 for macOS.

- **Virtual Speakers** on the Effects page: on headphones, the music plays from a pair of speakers in front of you instead of inside your head. Two built-in sets from the SADIE II database (Neumann KU100 dummy head): a treated studio room, and anechoic. Import your own: HeSuVi files, Impulcifer's measurements of your own ears, 4-channel files or two stereo files. It uses Equalizer APO's own convolver, like HeSuVi, and replaces crossfeed. Saved per device and in presets with **Include effects**.

- **Strength** in Assistant → Headphone Correction, 0–100 %, like a Dry/Wet control: apply only part of a correction. squig.link and your own measurements are fitted to a curve that far between the headphones and the target; AutoEQ presets scale each band's gain.
- Switching the EQ off is level-matched: the original plays at the loudness of the EQ (a `Preamp` line in Equalizer APO's configuration) instead of a few dB louder. Turn this off in **Settings → EQ Bypass**.

## 0.1.0-beta.3

Brings over the room-correction changes of Tapline 0.3.0 for macOS.

- Room correction guides the measurement: a map shows where to put the microphone next (your listening spot, then about 20 cm to each side, in front and behind) and how many positions are done, with a note once there are enough to correct.
- While measuring, Room correction shows which speaker is playing, the seconds left and the microphone level.
- Each room measurement is marked **Good**, **Fair** or **Measure again**: clipped, noisy, or clearly unlike the other positions.
- The room chart shows how much the positions disagree (a band of one standard deviation), and each position's curve with **Positions**.
- A warning when the output or the input of a room measurement is a virtual device (VB-Audio, Voicemeeter, SoundID Reference…): its software would end up in the measurement.
- **Correct below** now goes up to 20 kHz, on a log scale, so the EQ can also even out a crossover or tweeter problem. The default stays 500 Hz, which corrects only the room's bass.
- Releases come as an installer only. The portable `.zip` is gone: it had no uninstaller, so deleting it left Tapline's EQ in Equalizer APO's configuration.

## 0.1.0-beta.2

Brings over the fixes from Tapline 0.2.2 for macOS.

- Your EQ profiles and presets are no longer reset when part of Tapline's settings can't be read, for example after going back to an older version. Whatever can't be read is kept as it is, and changes made just before signing out or shutting down are saved.
- Invalid numbers (NaN, infinity) can no longer reach Equalizer APO's configuration. Imported EQ files with such values are skipped, and preamp values are limited to the range of the Preamp knob.
- Opening a different version of Tapline (for example after an update, or a copy run from another folder) replaces the running one instead of only showing its window.
- Room measurements are correct when the speakers and the microphone run at different sample rates (for example a 44.1 kHz interface and a 48 kHz measurement microphone).
- Searching the squig.link measurements is faster.

## 0.1.0-beta.1

First Windows build: a port of Tapline 0.2.1 for macOS, built on Equalizer APO.

- **Equalizer**: parametric EQ with up to 24 bands on a draggable graph, live output spectrum, A/B compare, undo, presets, automatic preamp. Each output device keeps its own EQ, and the EQ follows the default device even while Tapline is closed.
- **Headphone correction**: AutoEQ presets for 5,000+ headphones, fits from 40,000+ squig.link measurements, or your own measurement file.
- **Room correction**: measure speakers with a microphone, setup advice, room-mode correction, RME ADI-2 export.
- **Mixer**: per-app volume and mute (Windows' own app volumes) with level meters.
- **Effects**: balance, stereo width, mono, channel swap, headphone crossfeed, output gain.
- **Notification area**: a quick panel for power, output device, volume, EQ and the apps playing; global shortcuts Ctrl+Alt+Shift+P / B / K.
- English and Simplified Chinese.

Differences from macOS: Windows needs Equalizer APO installed on each output device; there is no limiter (keep the preamp on Auto); per-app bypass is not available (exclusive-mode and ASIO apps are never processed); the spectrum shows the output only.
