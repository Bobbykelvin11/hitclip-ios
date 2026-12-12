# HitClip

A free, on-device professional clipping studio for iPhone: turn long videos into ready-to-post vertical clips.

## New in 1.1 (build 2)
- **Split sizes**: every clip card shows exact start–end timecodes, finished length and estimated file size (MB, from the source bitrate), updated live as edits change.
- **Group / batch clipping**: Select All, Batch Edit (framing, speed, captions, caption style, hook banner, Color Punch, dead-air cut, zooms, progress bar, voice effect, background music) across all ticked clips in one tap, and Export All Selected with a "Clip X of N" progress bar.
- **Split into Parts / Interval** (on import or from any clip list) as well as Best-Moments AI.
- **1-on-1 Split Screen 9:16** for podcasts / interviews / reactions: left speaker on top, right speaker below, crisp divider, adjustable focus per speaker, swap.
- **Speed control** 0.5x–2.0x and **Pro Color Punch**.
- **Optional mic voiceover** per clip (live level meter, timer, re-record, preview, delete), saved with the clip so you can add it later.
- **Voice / sound effects** (AVAudioEngine offline: Original, Studio Clarity, Podcast Warm, Deep Voice, High Pitch, Radio / Lo-Fi).
- **Replace or mix background sound** from Files (.mp3 / .m4a / .wav), and a **3-channel mixer** (original 0–100% + mute, voiceover 0–150%, music 0–100%) with **Auto-Duck**.
- Files pickers use `UIDocumentPickerViewController(asCopy: true)` with clear status banners.

## Everything else
- **Import** from Photos or Files, or paste a link (direct .mp4/.mov, .m3u8 streams, or YouTube/TikTok/IG/X through your own Cobalt server).
- **Best moments**: on-device speech (English US / Nigeria / UK), loudness and pacing analysis, then Apple Intelligence (iOS 26) → your free Groq key → offline scoring.
- **Framing**: Auto Face-Track 9:16, 1-on-1 Split Screen, Fill 9:16 (blurred background), Original.
- **Animated captions** with word highlight: Bold Pop, Classic Box, Minimal Clean, Karaoke; editable text.
- **Post**: copy caption + hashtags and share, or post/schedule through Postiz or your own webhook.
- **Export** clean MP4s to the HitClip album in Photos or to Files.

Unsigned IPA from GitHub Actions (`build-ipa` workflow, artifact `HitClip-ipa`). Sideload with Sideloadly / AltStore.

Core logic lives in `Shared/Core` (Foundation only) and is tested with `swift test`.
