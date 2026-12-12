# HitClip

Turn a long video into ready-to-post vertical clips on your iPhone, for free.

- **Import** from Photos or Files, or paste a link (direct .mp4/.mov, .m3u8 streams, or YouTube/TikTok/IG/X through your own Cobalt server).
- **Best moments**: on-device speech (chunked, any length; English US / Nigeria / UK), loudness and pacing analysis, then Apple Intelligence (iOS 26) → your free Groq key → offline scoring. 3–8 ranked clips (15–60 s) with a viral score, hook, reason, write-up, comment question and 8–15 hashtags.
- **Engagement edits** (per clip): opening hook banner, dead-air trimming, subtle emphasis zooms, progress bar, end comment prompt.
- **Auto-reframe to 9:16** with Vision face tracking, plus Blur Fill and Original.
- **Animated captions**: Bold Pop, Classic Box, Minimal Clean, Karaoke, with word-by-word highlight, size, position and text editing.
- **Post**: copy caption + hashtags and share to TikTok / Instagram / YouTube / Facebook, or post/schedule through Postiz or your own webhook.
- **Export** clean MP4s (no source metadata) to the HitClip album in Photos or to Files.

Unsigned IPA from GitHub Actions (`build-ipa` workflow, artifact `HitClip-ipa`). Sideload with Sideloadly / AltStore.

Core logic lives in `Shared/Core` (Foundation only) and is tested with `swift test`.
