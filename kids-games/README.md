# Små spel / Mini Games

Mini games for a 4-year-old, published as a single multi-file Claude artifact
(`index.html` plus scripts and pre-recorded mp3 voice lines). No reading is
needed: everything is spoken aloud in Swedish or English, with a small
caption for the adult. There are no scores or failure states.

Games: color mixing (done), tower stacking with Matter.js physics, count the
animals, shadow match (all still to build).

## Layout

- `site/` - the artifact source: `index.html`, `style.css`, `app.js` (core:
  voice, sound effects, router, parent panel), `games/<game>.js`, and
  `lines.json` (generated, see below).
- `build_audio.py` - single source of truth for every spoken line. It writes
  `site/lines.json` and generates any missing `site/audio/<id>-<lang>.mp3`.
  Existing files are skipped, so delete a file to regenerate it, or drop your
  own recording in with the same name.
- `requirements.txt` - Python deps for `build_audio.py`.

`site/audio/` is not committed. It is rebuilt by `build_audio.py` and lives in
the published artifact.

## Voices

Microsoft Edge neural TTS through `edge-tts`, the same voices as the word
translation artifact:

| Language | Voice | Rate |
| --- | --- | --- |
| Swedish (`sv-SE`) | `sv-SE-SofieNeural` | -10% |
| English (`en-US`) | `en-US-JennyNeural` | -10% |

`edge-tts` needs outbound access to `speech.platform.bing.com`. In a cloud
session that host must be on the environment's network allowlist, and the
request must go through the session proxy (`build_audio.py` reads
`HTTPS_PROXY` and passes it as `--proxy`).

Earlier attempts that were dropped: Piper `sv_SE-nst-medium` (poor Swedish)
and Meta MMS-TTS-swe (flat). The page falls back to browser speech synthesis
if an mp3 is missing.

## Build and publish

```sh
python3 -m venv venv && venv/bin/pip install -r requirements.txt
venv/bin/python build_audio.py          # run from this folder; edge-tts must reach the Edge TTS host
```

Then publish `site/` (including `audio/`) as a multi-file artifact with the
`publish_files` tool, one `as`/`path` entry per file. Preview locally with
`python3 -m http.server -d site`.

## Adding a game

1. Add its spoken lines in `build_audio.py` (or in a `lines_more.py` next to
   it that defines `add_more(add, cap)`), then rerun the script.
2. Create `site/games/<id>.js` that registers `KG.games.<id>` with `id`,
   `nameLine`, `color`, `dark`, `icon` (SVG string), `howto: {sv, en}`,
   `start(el)` and `stop()`.
3. Add a `<script>` tag for it in `site/index.html`.

Say lines with `KG.say(id)` (resolves `true` when finished, `false` if it was
interrupted) and use `KG.sfx.*` for synthesized sounds.
