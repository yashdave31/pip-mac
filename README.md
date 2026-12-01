# Pip

A small macOS menu bar app that records your calls: screen, the other person's voice and yours, in one video. It writes a transcript on your Mac and uploads the video and transcript to your own Google Cloud Storage or Amazon S3 bucket. No bot joins the call and there is no account.

- Notices when your mic is in use and offers to record, or press Control+Option+R.
- On-device transcription: Parakeet (fast, English and European languages) or Whisper (Hindi, Hinglish and more). Automatic mode picks one per call.
- Speaker labels ("You", "Speaker 1", ...) you can rename; searchable across all calls.
- Private replay links that expire after 7 days.
- Small menu bar app; the transcription helper starts after a call and exits when done.


## Build

Needs macOS 14+ and the Swift toolchain (Xcode).

```bash
./build.sh                 # builds Pip.app (menu bar agent + PipCore.app + PipTranscribe helper)
SKIP_TRANSCRIBE=1 ./build.sh   # quicker UI-only build
```

The app is ad-hoc signed, so macOS asks you to approve it once (System Settings, Privacy & Security, Open Anyway). Speech models download on first use. `.github/workflows/build.yml` builds on CI and produces a notarized DMG when signing secrets are set.

## Layout

- `Sources/` : the menu bar agent and PipCore (recording, library, upload).
- `Transcribe/` : `PipTranscribe`, the on-device transcription helper (FluidAudio, WhisperKit).
- `website/` : the marketing site (`build.py` generates the pages).

## License

GPL-3.0, see `LICENSE`. Copyright (C) 2026 Yash Dave.
