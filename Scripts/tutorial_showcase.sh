#!/usr/bin/env bash
# Plays every Learn Lyra lesson by itself and builds the written guide (and a video) from it.
#
#   ./Scripts/tutorial_showcase.sh
#
# What it does:
#   1. Builds "Lyra Dev.app" with the dev hooks (LYRA_DEV_HOOKS=1 LYRA_DEV_APP=1 ./Scripts/bundle_app.sh release)
#      unless it is there already. Delete it first when the code has changed.
#   2. Launches it once (1440x900). It plays every card's demo with the bundled sample songs, writes one picture per
#      card, and quits: about 20 minutes.
#   3. Exports the guide with TutorialMarkdown to docs/tutorial/README.md, pictures in docs/tutorial/images/
#      (<lessonID>--<stepID>.jpg, at most 1440 px wide).
#   4. If ffmpeg is installed: dist/lyra-tour.mp4, a slideshow of those pictures, 3 s each (dist/ is gitignored).
#
# Nothing is heard: LYRA_QA_SILENT=1 keeps the sound off every speaker. A window is open the whole time.
#
# YOUR DATA is not touched: "Lyra Dev" is an app of its own, with its own folder (~/Library/Application Support/Lyra Dev)
# and preferences, and may run beside Lyra. LYRA_QA_FRESH=0 keeps even its settings from being saved. Its own songs and
# history are set aside while this runs, so the pictures show nothing but the sample songs, and put back at the end.
#
# Environment:
#   LYRA_SHOWCASE_MAX_SECONDS   hard limit before the script stops the app itself (default 2400)
#   LYRA_SHOWCASE_NO_VIDEO=1    skip the video even when ffmpeg exists
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

APP="$ROOT_DIR/Lyra Dev.app"
BIN="$APP/Contents/MacOS/Lyra"
DOCS_DIR="$ROOT_DIR/docs/tutorial"
IMAGES_DIR="$DOCS_DIR/images"
MAX_SECONDS="${LYRA_SHOWCASE_MAX_SECONDS:-2400}"

if pgrep -f "$BIN" > /dev/null 2>&1; then
    echo "error: Lyra Dev is running. Quit it first." >&2
    exit 1
fi

# 1. A build with the dev hooks compiled in.
if [[ ! -x "$BIN" ]] || ! grep -aq "LYRA_TUTORIAL_SHOWCASE" "$BIN"; then
    echo "▶ Building Lyra Dev.app..."
    LYRA_DEV_HOOKS=1 LYRA_DEV_APP=1 ./Scripts/bundle_app.sh release
fi
if ! compgen -G "$APP/Contents/Resources/Samples/*.m4a" > /dev/null; then
    echo "error: $APP has no sample songs (Contents/Resources/Samples). Run Scripts/fetch_samples.sh, then rebuild." >&2
    exit 1
fi

DATA="$HOME/Library/Application Support/Lyra Dev"
ASIDE="$DATA (set aside by tutorial_showcase)"
if [[ -e "$ASIDE" ]]; then
    echo "error: \"$ASIDE\" is still there from a run that was cut off. Move it back to \"$DATA\" first." >&2
    exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lyra-showcase.XXXXXX")"
LYRA_PID=""
cleanup() {
    if [[ -n "$LYRA_PID" ]] && kill -0 "$LYRA_PID" 2>/dev/null; then
        kill -TERM "$LYRA_PID" 2>/dev/null || true
        wait "$LYRA_PID" 2>/dev/null || true
    fi
    if [[ -e "$ASIDE" ]]; then
        rm -rf "$DATA"
        mv "$ASIDE" "$DATA"
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir -p "$WORK_DIR/images"
if [[ -d "$DATA" ]]; then mv "$DATA" "$ASIDE"; mkdir -p "$DATA"; fi

# Runs Lyra Dev with the given environment (the remaining arguments) and waits for it, with a hard time limit.
run_lyra() {
    local label="$1"; shift
    env LYRA_QA_FRESH=0 LYRA_QA_SILENT=1 "$@" "$BIN" > "$WORK_DIR/$label.log" 2>&1 &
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

# 2. Every lesson, one after another.
echo "▶ Playing every lesson, silently (about 20 minutes)..."
run_lyra "lessons" \
    LYRA_TUTORIAL_SHOWCASE=all \
    LYRA_WINDOW_SIZE=1440x900 \
    LYRA_TUTORIAL_SNAPSHOT_DIR="$WORK_DIR/images" \
    LYRA_TUTORIAL_QUIT_WHEN_DONE=1 \
    LYRA_TUTORIAL_TIMEOUT="$((MAX_SECONDS - 60))"
COUNT="$(find "$WORK_DIR/images" -name '*.png' | wc -l | tr -d ' ')"
echo "  $COUNT pictures"
if [[ "$COUNT" -eq 0 ]]; then
    echo "✗ No pictures were written. Lyra's log:" >&2
    tail -n 30 "$WORK_DIR/lessons.log" >&2 || true
    exit 1
fi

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
run_lyra "markdown" LYRA_TUTORIAL_EXPORT_MARKDOWN="$WORK_DIR/README.md"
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
