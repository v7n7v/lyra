#!/usr/bin/env bash
# Runs the Learn Lyra tour unattended and builds the written guide (and a video) from it.
#
#   ./Scripts/tutorial_showcase.sh
#
# What it does:
#   1. Builds Lyra.app with the dev hooks if it is missing or was built without them
#      (LYRA_DEV_HOOKS=1 ./Scripts/bundle_app.sh release). Never ship that build: package_release.sh rebuilds.
#   2. Launches Lyra (the bundle's own binary) twice, "lite" (1440x900) then "advanced" (1600x1000). Each run plays
#      every step's demo with the bundled sample songs, writes one picture per step, and quits.
#   3. Exports the guide with TutorialMarkdown to docs/tutorial/README.md, pictures in docs/tutorial/images/
#      (<lessonID>--<stepID>.jpg, at most 1440 px wide).
#   4. If ffmpeg is installed: dist/lyra-tour.mp4, a slideshow of those pictures, 3 s each (dist/ is gitignored).
#
# It plays real audio and opens a Lyra window for several minutes: run it when you are not DJing, and quit
# any running Lyra first (the script refuses to start otherwise).
#
# YOUR DATA: Lyra has no environment override for where it keeps its data (~/Library/Application Support/Lyra
# and the com.glassdeck.studio preferences), and macOS ignores a changed $HOME for it, so the run cannot use a
# temporary profile. What protects it instead:
#   - LYRA_QA_INTERFACE_MODE is set, so the run never saves settings.json (the hook refuses to run without it);
#   - before it quits, the hook puts your queue (songs and played marks) and your Learn Lyra progress back as
#     they were. That also holds when the run ends by Ctrl-C, by the script's own timeout (SIGTERM) or by
#     the hook's timeout: all of them quit Lyra normally, and the restore runs on the way out.
# What still lands in your profile: the sample songs show up in Mix History, hot cues / mix points the lessons
# set on the sample songs, and the analysis / waveform caches for them. None of it touches your own tracks.
# Only if Lyra is killed hard (SIGKILL, a crash, power loss) does the restore not run: then check your queue.
#
# Environment:
#   LYRA_SHOWCASE_MAX_SECONDS   hard limit per run before the script stops Lyra itself (default 2400)
#   LYRA_SHOWCASE_NO_VIDEO=1    skip the video even when ffmpeg exists
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

APP="$ROOT_DIR/Lyra.app"
BIN="$APP/Contents/MacOS/Lyra"
DOCS_DIR="$ROOT_DIR/docs/tutorial"
IMAGES_DIR="$DOCS_DIR/images"
MAX_SECONDS="${LYRA_SHOWCASE_MAX_SECONDS:-2400}"
# Lite fits 1440x900. Advanced needs 920 pt of height for its waveform strip and 1480 pt of width for the full top
# bar; 1600x1000 also fits a 1080p screen. (Its crate drawer has no room at that height: the lessons open the full
# crate instead, as they do for anyone with a window that size.)
window_size() { [[ "$1" == "advanced" ]] && echo "1600x1000" || echo "1440x900"; }

if pgrep -x Lyra > /dev/null 2>&1; then
    echo "error: Lyra is running. Quit it first (the showcase uses your real Lyra data folder)." >&2
    exit 1
fi

# 1. A build with the dev hooks compiled in.
if [[ ! -x "$BIN" ]] || ! grep -aq "LYRA_TUTORIAL_SHOWCASE" "$BIN"; then
    echo "▶ Building Lyra.app with the dev hooks..."
    LYRA_DEV_HOOKS=1 ./Scripts/bundle_app.sh release
fi
if ! compgen -G "$APP/Contents/Resources/Samples/*.m4a" > /dev/null; then
    echo "error: $APP has no sample songs (Contents/Resources/Samples). Run Scripts/fetch_samples.sh, then rebuild." >&2
    exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lyra-showcase.XXXXXX")"
LYRA_PID=""
cleanup() {
    if [[ -n "$LYRA_PID" ]] && kill -0 "$LYRA_PID" 2>/dev/null; then
        kill -TERM "$LYRA_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir -p "$WORK_DIR/lite" "$WORK_DIR/advanced"

echo "⚠️  Lyra is about to play music and open a window for several minutes. Ctrl-C within 5 s to cancel."
sleep 5

# Runs Lyra with the given environment (the remaining arguments) and waits for it, with a hard time limit.
run_lyra() {
    local label="$1"; shift
    env "$@" "$BIN" > "$WORK_DIR/$label.log" 2>&1 &
    LYRA_PID=$!
    local waited=0
    while kill -0 "$LYRA_PID" 2>/dev/null; do
        if (( waited >= MAX_SECONDS )); then
            echo "✗ $label: still running after ${MAX_SECONDS}s, stopping it" >&2
            kill -TERM "$LYRA_PID" 2>/dev/null || true
            sleep 5
            kill -KILL "$LYRA_PID" 2>/dev/null || true
            break
        fi
        sleep 2
        waited=$((waited + 2))
    done
    wait "$LYRA_PID" 2>/dev/null || true
    LYRA_PID=""
}

# 2. The two tours.
for MODE in lite advanced; do
    echo "▶ Playing the $MODE tour..."
    run_lyra "$MODE" \
        LYRA_TUTORIAL_SHOWCASE="$MODE" \
        LYRA_QA_INTERFACE_MODE="$MODE" \
        LYRA_WINDOW_SIZE="$(window_size "$MODE")" \
        LYRA_TUTORIAL_SNAPSHOT_DIR="$WORK_DIR/$MODE" \
        LYRA_TUTORIAL_QUIT_WHEN_DONE=1 \
        LYRA_TUTORIAL_TIMEOUT="$((MAX_SECONDS - 60))"
    COUNT="$(find "$WORK_DIR/$MODE" -name '*.png' | wc -l | tr -d ' ')"
    echo "  $COUNT pictures"
    if [[ "$COUNT" -eq 0 ]]; then
        echo "✗ The $MODE tour wrote no pictures. Lyra's log:" >&2
        tail -n 30 "$WORK_DIR/$MODE.log" >&2 || true
        exit 1
    fi
done

# Lessons for both consoles (Welcome, Your music) are in both tours: keep the Lite pictures.
mkdir -p "$WORK_DIR/images"
cp "$WORK_DIR"/lite/*.png "$WORK_DIR/images/"
cp -n "$WORK_DIR"/advanced/*.png "$WORK_DIR/images/" || true

# Pictures: at most 1440 px wide (a retina window renders at 2x), as JPEG at quality 75. The labels stay sharp
# and the whole guide is about 12 MB instead of ~48 MB of PNG.
for PNG in "$WORK_DIR"/images/*.png; do
    WIDTH="$(sips -g pixelWidth "$PNG" 2>/dev/null | awk '/pixelWidth/ { print $2 }')"
    if [[ -n "$WIDTH" && "$WIDTH" -gt 1440 ]]; then
        sips --resampleWidth 1440 "$PNG" > /dev/null
    fi
    sips -s format jpeg -s formatOptions 75 "$PNG" --out "${PNG%.png}.jpg" > /dev/null
    rm "$PNG"
done

# 3. The written guide.
echo "▶ Writing the guide..."
run_lyra "markdown" \
    LYRA_TUTORIAL_EXPORT_MARKDOWN="$WORK_DIR/README.md" \
    LYRA_QA_INTERFACE_MODE=advanced
if [[ ! -s "$WORK_DIR/README.md" ]]; then
    echo "✗ The guide was not written. Lyra's log:" >&2
    tail -n 30 "$WORK_DIR/markdown.log" >&2 || true
    exit 1
fi

# Only now replace what is in the repo.
mkdir -p "$DOCS_DIR"
rm -rf "$IMAGES_DIR"
mkdir -p "$IMAGES_DIR"
cp "$WORK_DIR"/images/*.jpg "$IMAGES_DIR/"
cp "$WORK_DIR/README.md" "$DOCS_DIR/README.md"

# Every picture the guide refers to should exist.
MISSING=0
while IFS= read -r REF; do
    if [[ ! -f "$DOCS_DIR/$REF" ]]; then
        echo "⚠️  the guide refers to $REF but there is no picture for it" >&2
        MISSING=$((MISSING + 1))
    fi
done < <(grep -o 'images/[A-Za-z0-9._-]*\.jpg' "$DOCS_DIR/README.md" | awk '!seen[$0]++')

# 4. Video (optional).
VIDEO=""
if [[ "${LYRA_SHOWCASE_NO_VIDEO:-0}" != "1" ]] && command -v ffmpeg > /dev/null 2>&1; then
    echo "▶ Rendering the video..."
    mkdir -p dist
    LIST="$WORK_DIR/slides.txt"
    : > "$LIST"
    LAST=""
    while IFS= read -r REF; do
        [[ -f "$DOCS_DIR/$REF" ]] || continue
        printf "file '%s'\nduration 3\n" "$DOCS_DIR/$REF" >> "$LIST"
        LAST="$DOCS_DIR/$REF"
    done < <(grep -o 'images/[A-Za-z0-9._-]*\.jpg' "$DOCS_DIR/README.md" | awk '!seen[$0]++')
    if [[ -n "$LAST" ]]; then
        printf "file '%s'\n" "$LAST" >> "$LIST"     # the concat demuxer needs the last file repeated
        ffmpeg -y -loglevel error -f concat -safe 0 -i "$LIST" \
            -vf "scale=1280:-2,format=yuv420p" -r 30 -c:v libx264 -pix_fmt yuv420p dist/lyra-tour.mp4
        VIDEO="dist/lyra-tour.mp4"
    fi
elif [[ "${LYRA_SHOWCASE_NO_VIDEO:-0}" != "1" ]]; then
    echo "ℹ︎ ffmpeg not found: skipping the video (brew install ffmpeg)"
fi

echo
echo "✅ Done. Wrote:"
echo "   docs/tutorial/README.md"
echo "   docs/tutorial/images/ ($(find "$IMAGES_DIR" -name '*.jpg' | wc -l | tr -d ' ') pictures)"
[[ -n "$VIDEO" ]] && echo "   $VIDEO"
if [[ "$MISSING" -gt 0 ]]; then
    echo "⚠️  $MISSING pictures the guide refers to are missing (see above)."
fi
