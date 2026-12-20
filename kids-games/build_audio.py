"""Single source of truth for every spoken line.

Writes site/lines.json (used by the page for captions + audio file names) and
synthesizes any missing site/audio/<id>-<lang>.mp3 with Edge neural TTS (edge-tts) + ffmpeg.
Re-running only generates files that do not exist yet.  Delete a file to
regenerate it, or drop your own recording in with the same name.
"""
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SITE = os.path.join(HERE, "site")
AUDIO = os.path.join(SITE, "audio")

COLORS = {
    "red": ("rött", "red"),
    "yellow": ("gult", "yellow"),
    "blue": ("blått", "blue"),
    "white": ("vitt", "white"),
    "green": ("grönt", "green"),
    "orange": ("orange", "orange"),
    "purple": ("lila", "purple"),
    "pink": ("rosa", "pink"),
    "brown": ("brunt", "brown"),
    "lightblue": ("ljusblått", "light blue"),
}
MIX_PAIRS = [
    ("red", "yellow", "orange"),
    ("blue", "yellow", "green"),
    ("red", "blue", "purple"),
    ("red", "white", "pink"),
    ("blue", "white", "lightblue"),
    ("red", "green", "brown"),
]


def cap(s):
    return s[0].upper() + s[1:]


LINES = {}


def add(i, sv, en):
    LINES[i] = {"sv": sv, "en": en}


# --- shared
add("game_mix", "Blanda färger", "Mix colors")
add("game_tower", "Bygg ett torn", "Build a tower")
add("game_count", "Räkna djuren", "Count the animals")
add("game_shadow", "Hitta skuggan", "Find the shadow")
add("fb_try", "Prova igen!", "Try again!")

# --- color mixing
add("mix_tap", "Tryck på burkarna och häll i skålen!",
    "Tap the jars to pour them into the bowl!")
add("mix_pick", "Vilken färg blev det?", "Which color did it make?")
for key, (sv, en) in COLORS.items():
    add("c_" + key, cap(sv) + ".", cap(en) + ".")
for a, b, r in MIX_PAIRS:
    add(f"mix_ask_{a}_{b}",
        f"Vad blir det när vi blandar {COLORS[a][0]} och {COLORS[b][0]}?",
        f"What do we get when we mix {COLORS[a][1]} and {COLORS[b][1]}?")
    add(f"mix_win_{a}_{b}",
        f"{cap(COLORS[a][0])} och {COLORS[b][0]} blir {COLORS[r][0]}!",
        f"{cap(COLORS[a][1])} and {COLORS[b][1]} make {COLORS[r][1]}!")

# --- tower
add("tower_intro", "Bygg ett högt torn! Dra en bit och släpp den.",
    "Build a tall tower! Drag a piece and let go.")
add("tower_goal", "Bygg upp till den streckade linjen!", "Build up to the dotted line!")
add("tower_turn", "Tryck på en bit för att vrida den.", "Tap a piece to turn it.")
add("tower_win", "Vilket högt torn! Hurra!", "What a tall tower! Hooray!")
add("tower_fall", "Hoppsan! Nu bygger vi igen!", "Oops! Let's build again!")

# --- counting
NUMS = [("ett", "one"), ("två", "two"), ("tre", "three"), ("fyra", "four"), ("fem", "five"),
        ("sex", "six"), ("sju", "seven"), ("åtta", "eight"), ("nio", "nine"), ("tio", "ten")]
for k, (sv, en) in enumerate(NUMS, 1):
    add(f"n_{k}", cap(sv) + ".", cap(en) + ".")
    add(f"count_win_{k}", f"Ja! Det är {sv}!", f"Yes! There {'is' if k == 1 else 'are'} {en}!")
add("count_how", "Hur många var det?", "How many were there?")
# id: (Swedish definite, Swedish plural, English definite, English plural)
ITEMS = {
    "cat": ("katten", "katter", "the cat", "cats"),
    "dog": ("hunden", "hundar", "the dog", "dogs"),
    "chick": ("kycklingen", "kycklingar", "the chick", "chicks"),
    "fish": ("fisken", "fiskar", "the fish", "fish"),
    "frog": ("grodan", "grodor", "the frog", "frogs"),
    "apple": ("äpplet", "äpplen", "the apple", "apples"),
    "car": ("bilen", "bilar", "the car", "cars"),
}
for key, (dsv, psv, den, pen) in ITEMS.items():
    if key != "car":
        add(f"count_ask_{key}", f"Hur många {psv} är det? Tryck på dem och räkna!",
            f"How many {pen} are there? Tap them and count!")
    add(f"sh_ask_{key}", f"Var är skuggan av {dsv}?", f"Where is the shadow of {den}?")
    add(f"sh_win_{key}", f"Ja! Det är {dsv}!", f"Yes! It is {den}!")


CA_BUNDLE = "/root/.ccr/ca-bundle.crt"
EDGE = {"sv": "sv-SE-SofieNeural", "en": "en-US-JennyNeural"}
RATE = "-10%"  # slightly slower, gentler pace for a small listener


def synth(lang, text, out_mp3):
    """Microsoft Edge neural TTS via edge-tts (same voices as the word-translation artifact)."""
    raw = out_mp3[:-4] + ".raw.mp3"
    proxy = os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy") or ""
    cmd = [sys.executable, "-m", "edge_tts", "--voice", EDGE[lang], "--rate=" + RATE,
           "--text", text, "--write-media", raw]
    if proxy:
        cmd += ["--proxy", proxy]
    env = dict(os.environ)
    if os.path.exists(CA_BUNDLE):  # cloud-session proxy CA
        env["SSL_CERT_FILE"] = CA_BUNDLE
    for attempt in range(4):  # the Edge service occasionally drops a request
        r = subprocess.run(cmd, env=env, check=False)
        if r.returncode == 0 and os.path.exists(raw):
            break
        time.sleep(2 * (attempt + 1))
    else:
        raise RuntimeError(f"edge-tts failed for {lang}: {text!r}")
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", raw, "-af", "loudnorm=I=-18:TP=-2",
         "-ac", "1", "-ar", "24000", "-codec:a", "libmp3lame", "-b:a", "48k", out_mp3],
        check=True)
    os.remove(raw)


def main():
    os.makedirs(AUDIO, exist_ok=True)
    with open(os.path.join(SITE, "lines.json"), "w", encoding="utf-8") as f:
        json.dump(LINES, f, ensure_ascii=False, indent=1)
    made = 0
    for i, t in LINES.items():
        for lang in ("sv", "en"):
            out = os.path.join(AUDIO, f"{i}-{lang}.mp3")
            if os.path.exists(out):
                continue
            synth(lang, t[lang], out)
            made += 1
    print(f"{len(LINES)} lines, {made} mp3 files generated", file=sys.stderr)


if __name__ == "__main__":
    main()
