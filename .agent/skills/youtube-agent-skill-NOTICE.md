# YouTube Agent Skills — Upstream Notice

The `yt-*` skills in this directory (11 skills) and the six Python tools inside
them come from the open-source project below, imported with the repository
owner's approval on 2026-12-29.

- Source: https://github.com/Jakeschincariol/youtube-agent-skill
- Upstream commit: a2feb2104981a375ffd4f87ee04f4f5344ac43c6
- License: MIT — full text in `youtube-agent-skill-LICENSE.txt` in this directory
- Copyright: (c) 2026 Jake Schincariol

## Skills

`yt-script`, `yt-package`, `yt-edit`, `yt-comment`, `yt-plan`, `yt-viral`,
`yt-retention`, `yt-shorts`, `yt-seo`, `yt-chapters`, `yt-audit`

## Placement adaptations for this repository

- Skills live under `.agent/skills/yt-*/` (upstream: `skills/yt-*/`).
- The upstream `templates/voice.md` lives at `.agent/templates/youtube-voice.md`.
  Copy it to `~/.claude/youtube/voice.md` and fill it in before first use;
  every `yt-*` skill reads that voice profile.
- The tools are dependency-free Python 3 and were smoke-tested on import
  (hook scoring, title/thumbnail lint, dead-air list, chapter validation,
  retention report, outlier ranking).

## Operating boundary kept from upstream

Nothing in this pack publishes. Every skill writes and ends with an approval
question; the user uploads. No signup, no API key, no credentials are used.
