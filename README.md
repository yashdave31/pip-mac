# Pip

A small macOS menu bar app that records your calls: screen, the other person's voice and yours, in one video. It writes a transcript on your Mac and uploads the video and transcript to your own Google Cloud Storage or Amazon S3 bucket. No bot joins the call and there is no account.

- Notices when your mic is in use and offers to record, or press Control+Option+R.
- On-device transcription: Parakeet (fast, English and European languages), [TinyASR](https://github.com/dkaraush/tinyasr) (Hindi and Hinglish, about 70 MB of models) or Whisper (other languages). Automatic mode picks one per call.
- Speaker labels ("You", "Speaker 1", ...) you can rename; searchable across all calls.
- Private replay links that expire after 7 days.
- Optional AI notes: a summary, minutes (discussed, decisions) and action items per person, with your own OpenAI or OpenRouter key.
- Small menu bar app; the transcription helper starts after a call and exits when done.

## AI notes (optional)

Off until you add a key. In Settings, under AI notes, pick OpenAI or OpenRouter, choose a model from the provider's own list, and paste your API key (it stays in your Keychain; you pay the provider directly).

- Press **Generate notes** on a call to get a title, summary, what was discussed, decisions, and action items grouped by person. Names are the speaker labels in the transcript, so rename speakers and press Regenerate for real names.
- Notes are shown at the top of the replay page when you copy a share link, so generate them first.
- Nothing is sent unless you press the button. The **Write notes after every call** switch is off by default; when on, each call's transcript goes to the provider you chose as soon as it is written.
- Only the transcript text is sent, never audio or video. Notes are written by AI, so check them against the transcript.

## Build

Needs macOS 14+, the Swift toolchain (Xcode) and Rust (`cargo`, for TinyASR).

```bash
./build.sh                 # builds Pip.app (menu bar agent + PipCore.app + PipTranscribe helper)
SKIP_TRANSCRIBE=1 ./build.sh   # quicker UI-only build
```

The app is ad-hoc signed, so macOS asks you to approve it once (System Settings, Privacy & Security, Open Anyway). Speech models download on first use. `.github/workflows/build.yml` builds on CI and produces a notarized DMG when signing secrets are set.

## Layout

- `Sources/` : the menu bar agent and PipCore (recording, library, upload).
- `Transcribe/` : `PipTranscribe`, the on-device transcription helper (FluidAudio, WhisperKit).

## License

GPL-3.0, see `LICENSE`. Copyright (C) 2026 Yash Dave.
