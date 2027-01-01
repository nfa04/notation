# 0012: No platform audio decoders; limits on what a file may claim

**Status:** accepted. Adds to [0005](0005-own-audio-decoders.md).

## Context
Audio codecs are a lasting security surface. Using the platform's decoder first, and the project's own only for the web and the gaps, was looked at on 2026-12-31. No platform decoder can be reached from Dart with what the app already depends on: `just_audio` only plays, `record` only records.

## Decision
No platform decoder is added. The project's decoders get limits instead: sampling rate and channels (`checkFormat`), one piece of a file held in memory (`maxPieceBytes`, 128 MB), length of the sound (`maxAudioSeconds`, 24 hours), and a file read as a whole into memory (the browser) up to 512 MB.

## Alternatives
Platform decoders would take:
- Android: new code or bindings for `MediaExtractor`/`MediaCodec`.
- iOS and macOS: the same for `AVAssetReader` or `ExtAudioFile`.
- Windows: the same for Media Foundation.
- Linux: a new system dependency (GStreamer or ffmpeg).

Only the browser has one at hand (`decodeAudioData`), and the web is where the project's decoders were to stay anyway.

## Consequences
- Each platform decoder would be one more decoder of untrusted files, with its own formats and failures, while the project's stay needed for the web and the gaps.
- The hostile-input and fuzz tests (fixed seeds) of `pure_audio` remain the check on the decoders.
- To be looked at again if a dependency the app has gives access to decoded samples.
