# 0005: The project's own audio decoders

**Status:** accepted.

## Context
Transcripts need the sound of audio and video files (AAC, MP3, Opus, Vorbis, FLAC, WAV in several containers) as samples, on every platform, the browser included.

## Decision
`pure_audio/`, a package of decoders in plain Dart: no native code, no ffmpeg, no platform channels, so that it runs the same everywhere. It reads files in pieces.

## Alternatives
- ffmpeg.
- The platform's decoders through platform channels.

Both are named by the package as what it does without.

**The platform's decoders first, these for the web and the gaps** was looked at on 2026-12-31 and not done: no platform decoder can be reached from Dart with what the app already depends on (`just_audio` only plays, `record` only records). It would take new native code or bindings for Android (`MediaExtractor`/`MediaCodec`), for iOS and macOS (`AVAssetReader` or `ExtAudioFile`) and for Windows (Media Foundation), and a new system dependency on Linux (GStreamer or ffmpeg); only the browser has one at hand (`decodeAudioData`), and it is the place that has no other way. Each of those is another decoder of untrusted files with its own formats and failures, while these stay needed for the web and the gaps. What was done instead: limits on what a file may claim.

## Consequences
- One code path for all platforms, tested against the output of ffmpeg and libopus.
- The project maintains decoders that read files from anywhere: hostile-input and fuzz tests (fixed seeds) are part of the package.
- Limits: sampling rate and channels (`checkFormat`), one piece of a file held in memory (`maxPieceBytes`, 128 MB), length of the sound (`maxAudioSeconds`, 24 hours), and a file read as a whole into memory (the browser) up to 512 MB.
- Some formats are not supported (see `pure_audio/README.md`), and there are no encoders.
- Ported code keeps its licences (BSD-3-Clause for Opus, MPL-2.0 for AAC and MP3).

Sources: `pure_audio/README.md`, commits `2021ca8c` and `af18db64`.
