#!/usr/bin/env bash
# Generates the GitHub social preview, demo/social-preview.png: a 1280x640
# card with the project name and tagline on the left and, on the right, a real
# Neovim screen running direct.nvim on the demo project, with a few edits made
# and :w typed but not yet entered.
#
# The screen is not drawn by hand. Neovim runs demo/init.lua (the same setup
# as the README tour) and demo/social-preview.lua (the scene) under asciinema,
# agg renders the last frame, and ImageMagick lays out the card. Re-run it
# after a UI change and the preview follows.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
NVIM=${NVIM:-nvim}
ASCIINEMA=${ASCIINEMA:-asciinema}
AGG=${AGG:-agg}
MAGICK=${MAGICK:-magick}
PLUGIN_DIR=${PLUGIN_DIR:-"$SCRIPT_DIR/.plugins"}
OUTPUT=${OUTPUT:-"$SCRIPT_DIR/social-preview.png"}
# The README banner: the card at twice the size, cropped to BANNER_PAD
# pixels around its content, since the README needs no room for cropping.
OUTPUT_BANNER=${OUTPUT_BANNER:-"$SCRIPT_DIR/readme-banner.png"}
BANNER_PAD=${BANNER_PAD:-32}

# Everything that changes the picture. The font must be a Nerd Font, so the
# icons render: PREVIEW_FONT is the family agg looks up, and the two files
# are what ImageMagick draws the card's text with (found automatically in the
# usual font folders when not set).
PREVIEW_FONT=${PREVIEW_FONT:-CommitMono Nerd Font}
PREVIEW_FONT_REGULAR=${PREVIEW_FONT_REGULAR:-}
PREVIEW_FONT_BOLD=${PREVIEW_FONT_BOLD:-}
# The terminal: big enough for the listing, small enough to stay legible
# when scaled into the card. agg renders at 30px, as the README tour does.
PREVIEW_TERM_SIZE=${PREVIEW_TERM_SIZE:-60x21}
PREVIEW_TERM_FONT_SIZE=${PREVIEW_TERM_FONT_SIZE:-30}

# The card. GitHub's social preview is 1280x640 and must stay under 1 MB; all
# content stays at least MARGIN pixels from the edges, where sites crop.
WIDTH=1280
HEIGHT=640
MARGIN=80
# tokyonight-night, the demo's colour scheme.
BG_TOP='#13141d'
BG_BOTTOM='#0c0d14'
FG='#c0caf5'
FG_SOFT='#a9b1d6'
BLUE='#7aa2f7'
GREEN='#9ece6a'
ORANGE='#ff9e64'

TAGLINE_1='Edit your filesystem like'
TAGLINE_2='a text buffer, and'
TAGLINE_3="undo it after you've saved."
POINTS=(
  "$GREEN|"$'\xef\x83\xa2'"|Undo and redo on disk"
  "$BLUE|"$'\xef\x83\xa8'"|Edit a whole tree in one save"
  "$ORANGE|"$'\xef\x80\x94'"|Deletes go to the trash"
)

usage() {
  cat <<'EOF'
Usage: social-preview.sh [--check]

Writes demo/social-preview.png and, cropped and at twice the size for the
README, demo/readme-banner.png (set OUTPUT and OUTPUT_BANNER to write
elsewhere). Needs Neovim, Git, asciinema 3, agg, ImageMagick 7 and a Nerd
Font; see the variables at the top of this script for everything that changes
the picture.

Options:
  --check   play the scene headless, press Enter on the :w, and check that
            the save succeeds; needs only Neovim and Git
EOF
}

MODE=render
case "${1:-}" in
  '') ;;
  --check) MODE=check ;;
  --help|-h) usage; exit 0 ;;
  *) echo "social-preview: unknown option: $1" >&2; usage >&2; exit 2 ;;
esac

die() { echo "social-preview: $*" >&2; exit 1; }

tools=("$NVIM" git)
[[ "$MODE" == check ]] || tools+=("$ASCIINEMA" "$AGG" "$MAGICK")
for tool in "${tools[@]}"; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found (see CONTRIBUTING.md)"
done

find_font() {
  local file=$1 dir found
  for dir in "$HOME/Library/Fonts" /Library/Fonts "$HOME/.local/share/fonts" \
    "$HOME/.fonts" /usr/local/share/fonts /usr/share/fonts; do
    [[ -d "$dir" ]] || continue
    found=$(find "$dir" -name "$file" -print -quit 2>/dev/null)
    [[ -n "$found" ]] && { echo "$found"; return 0; }
  done
  return 1
}
font_stem=${PREVIEW_FONT// /}
[[ "$MODE" == check || -n "$PREVIEW_FONT_REGULAR" ]] || PREVIEW_FONT_REGULAR=$(find_font "$font_stem-Regular.*") \
  || die "could not find $font_stem-Regular; set PREVIEW_FONT_REGULAR to the font file"
[[ "$MODE" == check || -n "$PREVIEW_FONT_BOLD" ]] || PREVIEW_FONT_BOLD=$(find_font "$font_stem-Bold.*") \
  || die "could not find $font_stem-Bold; set PREVIEW_FONT_BOLD to the font file"

# shellcheck source=demo/lib.sh
source "$SCRIPT_DIR/lib.sh"
[[ "$PLUGIN_DIR" == /* ]] || PLUGIN_DIR="$PWD/$PLUGIN_DIR"
[[ "$OUTPUT" == /* ]] || OUTPUT="$PWD/$OUTPUT"
[[ "$OUTPUT_BANNER" == /* ]] || OUTPUT_BANNER="$PWD/$OUTPUT_BANNER"
install_plugins

sandbox=$(mktemp -d "${TMPDIR:-/tmp}/direct-preview.XXXXXX")
trap 'rm -rf -- "$sandbox"' EXIT
workspace="$sandbox/my-plugin"
mkdir -p "$workspace" "$sandbox"/{data,state,cache}
create_fixture "$workspace" >/dev/null

scene_env() {
  export XDG_DATA_HOME="$sandbox/data" XDG_STATE_HOME="$sandbox/state" XDG_CACHE_HOME="$sandbox/cache"
  export DIRECT_DEMO_REPO="$REPO_ROOT" DIRECT_DEMO_WORKSPACE="$workspace"
  export DIRECT_DEMO_PLUGINS="$PLUGIN_DIR" DIRECT_PREVIEW_DONE="$sandbox/done"
  export TERM=xterm-256color NVIM_TEST=1
}

# Play the scene with the save, and check the project it leaves, so the
# picture never shows a save that would be refused.
check_scene() (
  local path failed=0
  scene_env
  export DIRECT_PREVIEW_SAVE=1
  cd "$workspace"
  "$NVIM" --headless -u "$SCRIPT_DIR/init.lua" -c "luafile $SCRIPT_DIR/social-preview.lua" -- . \
    >/dev/null 2>&1 </dev/null || true
  [[ "$(cat "$sandbox/done" 2>/dev/null)" == ok* ]] \
    || die "the scene failed: $(cat "$sandbox/done" 2>/dev/null || echo 'no result')"
  for path in lua/my-plugin/strings.lua tests/config_spec.lua tests/init_spec.lua \
    tests/utils_spec.lua CHANGELOG.md; do
    [[ -e "$workspace/$path" ]] || { echo "social-preview: expected $path to exist" >&2; failed=1; }
  done
  for path in lua/my-plugin/utils.lua tests/config_test.lua scratch.txt; do
    [[ ! -e "$workspace/$path" ]] || { echo "social-preview: expected $path to be gone" >&2; failed=1; }
  done
  ((failed == 0)) || exit 1
  echo 'Passed: social preview scene'
)

if [[ "$MODE" == check ]]; then
  check_scene
  exit 0
fi

# Record the scene. Neovim writes $done once the screen is ready, with its
# PID; killing it then, rather than quitting, leaves the screen as the
# recording's last frame instead of the shell it would return to.
capture_screen() (
  local done="$sandbox/done" cast="$sandbox/preview.cast" command status pid
  scene_env
  cd "$workspace"
  printf -v command '%q ' "$NVIM" -u "$SCRIPT_DIR/init.lua" \
    -c "luafile $SCRIPT_DIR/social-preview.lua" -- .
  "$ASCIINEMA" rec --headless --quiet --overwrite --window-size "$PREVIEW_TERM_SIZE" \
    --command "$command" "$cast" &
  local recorder=$!
  for _ in $(seq 300); do
    [[ -s "$done" ]] && break
    kill -0 "$recorder" 2>/dev/null || break
    sleep 0.1
  done
  read -r status pid <"$done" 2>/dev/null || die 'the scene did not finish (no Neovim output)'
  [[ "$status" == ok ]] || { kill "$recorder" 2>/dev/null; die "the scene failed: $(cat "$done")"; }
  kill -9 "$pid"
  wait "$recorder" || true
  echo "Rendering the screen with agg"
  "$AGG" --quiet --font-family "$PREVIEW_FONT" --font-size "$PREVIEW_TERM_FONT_SIZE" \
    --last-frame-duration 1 "$cast" "$sandbox/preview.gif"
  # agg stores later frames as differences, so rebuild them, keep the last.
  "$MAGICK" "$sandbox/preview.gif" -coalesce -delete 0--2 "$sandbox/screen.png"
)

echo 'Recording the scene'
capture_screen

# Lay out the card at `scale` times its size (1 for GitHub's 1280x640, 2 for
# the README, which shows it at half its pixel size so it stays sharp on
# high-density screens), and write it to `output`.
compose_card() {
  local s=$1 output=$2
  local width=$((WIDTH * s)) height=$((HEIGHT * s)) margin=$((MARGIN * s))
  local screen="$sandbox/screen.png" tmp="$sandbox/card-$s"
  echo "Composing $output"
  # The terminal window: right of the text column, MARGIN from the top,
  # right and bottom edges, scaled to fit, with rounded corners and a soft
  # shadow.
  local win_x=$((600 * s)) radius=$((14 * s)) blur=$((24 * s)) drop=$((18 * s))
  local win_w=$((width - margin - win_x)) win_h=$((height - 2 * margin))
  local ww wh
  "$MAGICK" "$screen" -resize "${win_w}x${win_h}" "$tmp-win.png"
  read -r ww wh < <("$MAGICK" identify -format '%w %h\n' "$tmp-win.png")
  local win_y=$(((height - wh) / 2))
  "$MAGICK" "$tmp-win.png" \
    \( -size "${ww}x${wh}" xc:none -fill white \
       -draw "roundrectangle 0,0,$((ww - 1)),$((wh - 1)),$radius,$radius" \) \
    -alpha set -compose DstIn -composite \
    \( -size "${ww}x${wh}" xc:none -fill none -stroke "${BLUE}55" -strokewidth $((2 * s)) \
       -draw "roundrectangle $s,$s,$((ww - 1 - s)),$((wh - 1 - s)),$radius,$radius" \) \
    -compose Over -composite "$tmp-rounded.png"
  "$MAGICK" "$tmp-rounded.png" \( +clone -background black -shadow "70x${blur}+0+${drop}" \) \
    +swap -background none -layers merge +repage "$tmp-shadow.png"
  # The shadow grows the image by twice its blur on each side, less its drop.
  local shadow_x=$((win_x - 2 * blur)) shadow_y=$((win_y - 2 * blur + drop))
  # Where the content ends, for the README crop: the text starts at the left
  # margin and the title's top sits about 100px down; the window sets the rest.
  CONTENT_LEFT=$margin
  CONTENT_TOP=$((win_y < 100 * s ? win_y : 100 * s))
  CONTENT_RIGHT=$((win_x + ww))
  CONTENT_BOTTOM=$((win_y + wh))

  local args=(
    -size "${width}x${height}" "gradient:${BG_TOP}-${BG_BOTTOM}"
    # A soft blue glow behind the window.
    \( -size "${width}x${height}" xc:none -fill "${BLUE}26"
       -draw "ellipse $((win_x + ww / 2)),$((win_y + wh / 3)) $((420 * s)),$((260 * s)) 0,360"
       -blur "0x$((90 * s))" \)
    -compose Over -composite
    "$tmp-shadow.png" -geometry "+${shadow_x}+${shadow_y}" -composite
    # Text is placed by its baseline, so glyphs of any height line up.
    +gravity
  )
  # The name is drawn in three pieces so the dot can be blue. The font is
  # monospaced, so one character's advance places each piece.
  local name='direct.nvim' name_w advance
  name_w=$("$MAGICK" -font "$PREVIEW_FONT_BOLD" -pointsize $((60 * s)) -format '%[fx:w]' "label:$name" info:)
  advance=$((name_w / ${#name}))
  args+=(
    -font "$PREVIEW_FONT_BOLD" -pointsize $((60 * s))
    -fill "$FG" -annotate "+${margin}+$((150 * s))" 'direct'
    -fill "$BLUE" -annotate "+$((margin + 6 * advance))+$((150 * s))" '.'
    -fill "$FG" -annotate "+$((margin + 7 * advance))+$((150 * s))" 'nvim'
    -font "$PREVIEW_FONT_REGULAR" -pointsize $((27 * s))
    -fill "$FG_SOFT" -annotate "+${margin}+$((224 * s))" "$TAGLINE_1"
    -fill "$FG_SOFT" -annotate "+${margin}+$((262 * s))" "$TAGLINE_2"
    -font "$PREVIEW_FONT_BOLD" -fill "$GREEN" -annotate "+${margin}+$((300 * s))" "$TAGLINE_3"
  )
  local y=$((362 * s)) box=$((40 * s)) point colour icon text
  for point in "${POINTS[@]}"; do
    IFS='|' read -r colour icon text <<<"$point"
    args+=(
      \( -size "${box}x${box}" xc:none -fill "${colour}24"
         -draw "roundrectangle 0,0,$((box - 1)),$((box - 1)),$((10 * s)),$((10 * s))"
         -font "$PREVIEW_FONT_REGULAR" -pointsize $((20 * s)) -fill "$colour" -gravity center
         -annotate +0+0 "$icon" \)
      -gravity NorthWest -geometry "+${margin}+${y}" -composite +gravity
      -font "$PREVIEW_FONT_REGULAR" -pointsize $((21 * s)) -fill "$FG_SOFT"
      -annotate "+$((margin + 56 * s))+$((y + 27 * s))" "$text"
    )
    y=$((y + 56 * s))
  done

  mkdir -p "$(dirname -- "$output")"
  "$MAGICK" "${args[@]}" -alpha off -strip -define png:compression-level=9 "PNG24:$output"

  local out_w out_h out_bytes
  read -r out_w out_h out_bytes < <("$MAGICK" identify -format '%w %h %B\n' "$output")
  [[ "$out_w" == "$width" && "$out_h" == "$height" ]] \
    || die "expected ${width}x${height}, got ${out_w}x${out_h}"
  echo "Wrote $output (${out_w}x${out_h}, $((out_bytes / 1024)) KB)"
}

compose_card 1 "$OUTPUT"
# GitHub refuses a social preview of 1 MB or more.
bytes=$("$MAGICK" identify -format '%B' "$OUTPUT")
((bytes < 1000000)) || die "$OUTPUT is $bytes bytes; GitHub's limit is 1 MB"
compose_card 2 "$sandbox/card@2x.png"
pad=$((BANNER_PAD * 2))
crop_x=$((CONTENT_LEFT - pad))
crop_y=$((CONTENT_TOP - pad))
crop_w=$((CONTENT_RIGHT + pad - crop_x))
crop_h=$((CONTENT_BOTTOM + pad - crop_y))
# Even sizes, so the README's half-size width is a whole number of pixels.
crop_w=$((crop_w + crop_w % 2))
crop_h=$((crop_h + crop_h % 2))
"$MAGICK" "$sandbox/card@2x.png" -crop "${crop_w}x${crop_h}+${crop_x}+${crop_y}" +repage \
  -strip -define png:compression-level=9 "PNG24:$OUTPUT_BANNER"
echo "Wrote $OUTPUT_BANNER (${crop_w}x${crop_h}, shown at half size in the README)"
# The README shows the banner at half its width: keep that in step.
readme_width=$(sed -n 's/.*readme-banner\.png" width="\([0-9]*\)".*/\1/p' "$REPO_ROOT/README.md")
if [[ -n "$readme_width" && "$readme_width" != "$((crop_w / 2))" ]]; then
  echo "social-preview: README.md shows readme-banner.png at width=\"$readme_width\";" \
    "set it to \"$((crop_w / 2))\", half the banner's width" >&2
fi
