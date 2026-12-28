#!/usr/bin/env bash
set -euo pipefail

INPUT_DIR="${1:-./screenshots}"
RES_DIR="${RES_DIR:-./resources}"
OUT_DIR="${OUT_DIR:-./output}"
OUT_FORMAT="${OUT_FORMAT:-png}"                 # png (repo-ready), tga (Wii U meta/-ready), or both
MAKE_DRC="${MAKE_DRC:-0}"                       # Set to 1 to also output 854x480 bootDrcTex
REGION_MODE="${REGION_MODE:-none}"              # none = "Released: YYYY"; imports = non-USA only; all = always

# Layout constants (1280x720 px)
TEXT_LEFT_X="${TEXT_LEFT_X:-655}"               # Flush left with NINTENDO 3DS logo
TITLE_MAX_W="${TITLE_MAX_W:-500}"               # Usable width (655..1155, ~60px right margin)
TITLE_MAX_PT="${TITLE_MAX_PT:-48}"              # Max font size (short titles)
TITLE_MIN_1L_PT="${TITLE_MIN_1L_PT:-42}"        # Smallest size tried for single-line fit
TITLE_MIN_PT="${TITLE_MIN_PT:-26}"              # Floor for very long wrapped titles
TITLE_CENTER_Y="${TITLE_CENTER_Y:-375}"         # Midpoint between logo bottom (296) and Released top (458)
TITLE_MIN_TOP="${TITLE_MIN_TOP:-314}"           # Minimum clearance below logo (18px+)
REL_TOP_Y="${REL_TOP_Y:-458}"                   # Exact DS VC Released visible top edge

# Outer distance-field bevel constants (thickness & softness scale linearly with font size)
BEVEL_STYLE="${BEVEL_STYLE:-bevel}"                         # "bevel" (lit flat bevel + cone) or "ring" (symmetric ridge)
BEVEL_RATIO="${BEVEL_RATIO:-0.09}"                          # Outer bevel thickness as fraction of point size
BEVEL_AZIMUTH="${BEVEL_AZIMUTH:-90}"                        # Shade light angle (90 = straight overhead)
BEVEL_ELEVATION="${BEVEL_ELEVATION:-35}"                    # Shade light elevation in degrees
BEVEL_CONTOUR_OP="${BEVEL_CONTOUR_OP:-0.20}"                # Subtle uniform outer darkening on all sides
BEVEL_HI_OP="${BEVEL_HI_OP:-0.82}"                          # Lit slope white highlight opacity
BEVEL_SH_OP="${BEVEL_SH_OP:-0.38}"                          # Unlit slope black shadow opacity
BEVEL_FALLOFF="${BEVEL_FALLOFF:-1.40}"                      # Height-field curve (>1.0 tapers outer edge softly; 1.0 = linear)
BEVEL_PRE_BLUR_RATIO="${BEVEL_PRE_BLUR_RATIO:-0.35}"        # Pre-shade blur as fraction of bev4 (melts corner ridges)
BEVEL_POST_BLUR_RATIO="${BEVEL_POST_BLUR_RATIO:-0.25}"      # Post-shade wispy blur on bevel masks as fraction of bev4
TEXT_EDGE_BLUR_RATIO="${TEXT_EDGE_BLUR_RATIO:-0.14}"        # Slight glyph-edge softening as fraction of bev4
PAD1=20                                                     # Transparent 1x padding around rendered text bbox

case "$OUT_FORMAT" in
    png|tga|both) ;;
    *)
        printf 'Error: OUT_FORMAT must be png, tga, or both (got "%s").\n' "$OUT_FORMAT"
        exit 1
        ;;
esac

if [[ ! -d "$INPUT_DIR" ]]; then
    printf 'Usage: %s [screenshots_dir]\n' "$0"
    printf 'Error: directory "%s" not found.\n' "$INPUT_DIR"
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "Error: python3 is required for filename parsing, 3dstdb.xml lookup, and TGA export."
    exit 1
fi

# Fedora ships ImageMagick 7 (magick); fall back to convert on IM6 systems
if command -v magick >/dev/null 2>&1; then
    IM="magick"
    IDENTIFY="magick identify"
elif command -v convert >/dev/null 2>&1; then
    IM="convert"
    IDENTIFY="identify"
else
    echo "Error: ImageMagick (magick or convert) not found. On Fedora: sudo dnf install ImageMagick"
    exit 1
fi

for req in bootTvTex-3DS.png Rodin-B.otf Rodin-DB.otf; do
    if [[ ! -f "$RES_DIR/$req" ]]; then
        printf 'Error: missing required resource: %s/%s\n' "$RES_DIR" "$req"
        exit 1
    fi
done

if [[ ! -f "$RES_DIR/3dstdb.xml" ]]; then
    echo "Warning: No 3dstdb.xml found in $RES_DIR."
    echo "         Place the extracted 3dstdb.xml from https://www.gametdb.com/3DS/downloads into $RES_DIR/"
    echo "         Continuing without release years (unmatched lines will be skipped)."
fi

mkdir -p "$OUT_DIR"
REPORT_FILE="$OUT_DIR/batch_report.tsv"
printf 'file\tparsed_title\trelease_label\tyear\tcrop\tstatus\n' > "$REPORT_FILE"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
BATCH_FILE="$TMP_DIR/batch.nul"

# Export a flattened RGB PNG as a strict Wii U-compliant 24-bit uncompressed bottom-left TGA 2.0
# Sizes: 1280x720 -> 2,764,844 bytes; 854x480 -> 1,229,804 bytes (18B header + BGR + 26B footer)
export_wiiu_tga24() {
    local src_png="$1"
    local dst_tga="$2"
    local target_w="$3"
    local target_h="$4"

    "$IM" "$src_png" \
        -colorspace sRGB -background white -alpha remove -alpha off -depth 8 -flip rgb:- \
    | python3 -c '
import struct, sys
dst, w, h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
raw = bytearray(sys.stdin.buffer.read())
expected = w * h * 3
if len(raw) != expected:
    sys.exit(f"TGA export size mismatch for {dst}: got {len(raw)} bytes, expected {expected}")
raw[0::3], raw[2::3] = raw[2::3], raw[0::3]
header = struct.pack("<BBBHHBHHHHBB", 0, 0, 2, 0, 0, 0, 0, 0, w, h, 24, 0)
footer = b"\x00" * 8 + b"TRUEVISION-XFILE.\x00"
with open(dst, "wb") as fh:
    fh.write(header)
    fh.write(raw)
    fh.write(footer)
' "$dst_tga" "$target_w" "$target_h"
}

# Crisp 4x-supersampled text with wispy Euclidean outer distance-field bevel/cone
# Thickness & blur scale linearly with pt4; outputs exact bbox + PAD1 px border on all sides
render_vc_text() {
    local font="$1"
    local text="${2//%/%%}"
    local out="$3"
    local pt4="${4:-192}"
    local maxw4="${5:-2000}"
    local fill_col="${6:-#222222}"
    local mode="${7:-caption}"          # "label" (single line) or "caption" (wrapped)
    local interline4="${8:-0}"

    local pad4=$(( PAD1 * 4 ))          # 80px border at 4x (20px at 1x)
    local max_bev4=$(( (pad4 / 2) - 4 ))
    local bev4 qmax step_q pre_s post_s edge_s
    bev4="$(LC_ALL=C awk -v pt="$pt4" -v r="$BEVEL_RATIO" -v mx="$max_bev4" 'BEGIN {
        v = int(pt * r + 0.5);
        if (v < 4) v = 4;
        if (v > mx) v = mx;
        print v;
    }')"

    read -r pre_s post_s edge_s <<< "$(LC_ALL=C awk \
        -v b="$bev4" \
        -v pr="$BEVEL_PRE_BLUR_RATIO" \
        -v po="$BEVEL_POST_BLUR_RATIO" \
        -v er="$TEXT_EDGE_BLUR_RATIO" \
        'BEGIN { printf "%.2f %.2f %.2f\n", b * pr, b * po, b * er; }')"

    local pre_blur_args=()
    if LC_ALL=C awk -v s="$pre_s" 'BEGIN { exit !(s > 0.05) }'; then
        pre_blur_args=(-blur "0x${pre_s}")
    fi

    local post_blur_args=()
    if LC_ALL=C awk -v s="$post_s" 'BEGIN { exit !(s > 0.05) }'; then
        post_blur_args=(-blur "0x${post_s}")
    fi

    local base_tmp="${out%.png}_base.png"
    local mask_tmp="${out%.png}_mask.png"
    local bev_tmp="${out%.png}_bev.png"
    local contour_tmp="${out%.png}_contour.png"
    local shade_tmp="${out%.png}_shade.png"
    local sh_tmp="${out%.png}_sh.png"
    local hi_tmp="${out%.png}_hi.png"
    local lut_sh_tmp="${out%.png}_lut_sh.png"
    local lut_hi_tmp="${out%.png}_lut_hi.png"

    local text_args=()
    if [[ "$mode" == "label" ]]; then
        text_args=(label:"$text")
    else
        text_args=(-gravity West -size "${maxw4}x" -interline-spacing "$interline4" caption:"$text")
    fi

    "$IM" -background none -fill "$fill_col" \
        -font "$font" -pointsize "$pt4" \
        "${text_args[@]+"${text_args[@]}"}" \
        -trim +repage \
        -bordercolor none -border "$pad4" \
        "$base_tmp"

    "$IM" "$base_tmp" -alpha extract -alpha off -colorspace Gray "$mask_tmp"

    # Build tapered, softened Euclidean outer distance field:
    # 1.0 at glyph edge -> smooth concave falloff -> 0.0 at d=bev4, then pre-blurred to melt corner lines
    qmax="$("$IM" xc: -format '%[fx:quantumrange]' info:)"
    step_q="$(LC_ALL=C awk -v q="$qmax" -v b="$bev4" 'BEGIN { printf "%.0f", q / b }')"

    "$IM" "$mask_tmp" -threshold 50% -negate \
        -morphology Distance "Euclidean:4,${step_q}" \
        -negate -clamp \
        -evaluate pow "$BEVEL_FALLOFF" \
        "${pre_blur_args[@]+"${pre_blur_args[@]}"}" \
        "$bev_tmp"

    # Slightly soften glyph edges using pure fill_col RGB (avoids dark/transparent edge bleed)
    if LC_ALL=C awk -v s="$edge_s" 'BEGIN { exit !(s > 0.05) }'; then
        "$IM" "$mask_tmp" -blur "0x${edge_s}" \
            -background "$fill_col" -alpha shape \
            "$base_tmp"
    fi

    if [[ "$BEVEL_STYLE" == "ring" ]]; then
        # Symmetric omnidirectional wispy contour (closer to Pokemon Diamond)
        "$IM" \
            -size 1x64  gradient:'rgb(0,0,0)-rgb(26,26,26)' \
            -size 1x77  gradient:'rgb(26,26,26)-rgb(10,10,10)' \
            -size 1x115 gradient:'rgb(10,10,10)-rgb(0,0,0)' \
            -append -rotate -90 -alpha off -colorspace Gray "$lut_sh_tmp"

        "$IM" \
            -size 1x90 xc:'rgb(0,0,0)' \
            -size 1x84 gradient:'rgb(0,0,0)-rgb(70,70,70)' \
            -size 1x82 gradient:'rgb(70,70,70)-rgb(45,45,45)' \
            -append -rotate -90 -alpha off -colorspace Gray "$lut_hi_tmp"

        "$IM" "$bev_tmp" "$lut_sh_tmp" -clut \
            "${post_blur_args[@]+"${post_blur_args[@]}"}" \
            -background "#000000" -alpha shape "$sh_tmp"
        "$IM" "$bev_tmp" "$lut_hi_tmp" -clut \
            "${post_blur_args[@]+"${post_blur_args[@]}"}" \
            -background "#FFFFFF" -alpha shape "$hi_tmp"

        "$IM" "$sh_tmp" \
            "$hi_tmp" -compose Over -composite \
            "$base_tmp" -compose Over -composite \
            -filter Lanczos -resize 25% +repage \
            "$out"
    else
        # Directional wispy outer bevel + rounded corners (closer to Phoenix Wright)
        "$IM" "$bev_tmp" \
            "${post_blur_args[@]+"${post_blur_args[@]}"}" \
            -evaluate multiply "$BEVEL_CONTOUR_OP" \
            -background "#000000" -alpha shape \
            "$contour_tmp"

        "$IM" "$bev_tmp" -shade "${BEVEL_AZIMUTH}x${BEVEL_ELEVATION}" -clamp "$shade_tmp"

        local sh_bg sh_min sh_max hi_ok sh_ok inv_bg inv_min
        read -r sh_bg sh_min sh_max <<< "$("$IM" "$shade_tmp" -format '%[fx:100*p{0,0}] %[fx:100*minima] %[fx:100*maxima]' info:)"
        read -r hi_ok sh_ok inv_bg inv_min <<< "$(LC_ALL=C awk -v bg="$sh_bg" -v mn="$sh_min" -v mx="$sh_max" 'BEGIN {
            hi_ok = (mx > bg + 0.5) ? 1 : 0;
            sh_ok = (bg > mn + 0.5) ? 1 : 0;
            printf "%d %d %.4f %.4f\n", hi_ok, sh_ok, 100.0 - bg, 100.0 - mn;
        }')"

        if (( hi_ok == 1 )); then
            "$IM" "$shade_tmp" -level "${sh_bg}%,${sh_max}%" -clamp \
                "${post_blur_args[@]+"${post_blur_args[@]}"}" \
                -evaluate multiply "$BEVEL_HI_OP" \
                -background "#FFFFFF" -alpha shape \
                "$hi_tmp"
        else
            "$IM" "$bev_tmp" -alpha transparent "$hi_tmp"
        fi

        if (( sh_ok == 1 )); then
            "$IM" "$shade_tmp" -negate -level "${inv_bg}%,${inv_min}%" -clamp \
                "${post_blur_args[@]+"${post_blur_args[@]}"}" \
                -evaluate multiply "$BEVEL_SH_OP" \
                -background "#000000" -alpha shape \
                "$sh_tmp"
        else
            "$IM" "$bev_tmp" -alpha transparent "$sh_tmp"
        fi

        # Layer order: wispy uniform contour -> shaded shadow slope -> lit white bevel -> softened glyph fill
        "$IM" "$contour_tmp" \
            "$sh_tmp" -compose Over -composite \
            "$hi_tmp" -compose Over -composite \
            "$base_tmp" -compose Over -composite \
            -filter Lanczos -resize 25% +repage \
            "$out"
    fi

    rm -f "$base_tmp" "$mask_tmp" "$bev_tmp" "$contour_tmp" "$shade_tmp" \
          "$sh_tmp" "$hi_tmp" "$lut_sh_tmp" "$lut_hi_tmp"
}

# Dynamically scale the title: bigger on 1 line for short titles, smaller on 2 roomy lines for long titles
fit_and_render_title() {
    local font="$1"
    local raw_text="$2"
    local escaped_text="${2//%/%%}"
    local out="$3"
    local maxw4=$(( TITLE_MAX_W * 4 ))
    local max_h4=416                    # 104px max visible height at 1x (keeps clear margin top & bottom)

    local best_mode="caption"
    local best_pt4=$(( TITLE_MIN_PT * 4 ))
    local best_il4=$(( (best_pt4 * 12) / 100 ))
    local found=0
    local pt pt4 il4 pw ph max_2l_h4

    # Pass 1: try a single crisp line from TITLE_MAX_PT down to TITLE_MIN_1L_PT
    for (( pt = TITLE_MAX_PT; pt >= TITLE_MIN_1L_PT; pt -= 2 )); do
        pt4=$(( pt * 4 ))
        read -r pw ph <<< "$("$IM" -background none -fill black \
            -font "$font" -pointsize "$pt4" \
            label:"$escaped_text" -trim +repage \
            -format '%w %h' info: 2>/dev/null || echo '99999 99999')"
        if [[ "$pw" =~ ^[0-9]+$ ]] && (( pw <= maxw4 )); then
            best_mode="label"
            best_pt4="$pt4"
            best_il4=0
            found=1
            break
        fi
    done

    # Pass 2: wrap to at most 2 roomy lines with proportional line spacing (12% of pt)
    if (( found == 0 )); then
        for (( pt = TITLE_MAX_PT; pt >= TITLE_MIN_PT; pt -= 2 )); do
            pt4=$(( pt * 4 ))
            il4=$(( (pt4 * 12) / 100 ))
            max_2l_h4=$(( (pt4 * 245) / 100 + il4 ))
            if (( max_2l_h4 > max_h4 )); then
                max_2l_h4="$max_h4"
            fi

            read -r pw ph <<< "$("$IM" -background none -fill black -gravity West \
                -font "$font" -pointsize "$pt4" -size "${maxw4}x" \
                -interline-spacing "$il4" \
                caption:"$escaped_text" -trim +repage \
                -format '%w %h' info: 2>/dev/null || echo '99999 99999')"

            if [[ "$pw" =~ ^[0-9]+$ && "$ph" =~ ^[0-9]+$ ]] && (( pw <= maxw4 && ph <= max_2l_h4 )); then
                best_mode="caption"
                best_pt4="$pt4"
                best_il4="$il4"
                found=1
                break
            fi
        done
    fi

    render_vc_text "$font" "$raw_text" "$out" "$best_pt4" "$maxw4" "#222222" "$best_mode" "$best_il4"
}

# Parse filenames, detect dual-screen PNGs, and match 3dstdb.xml to a temp file
parse_batch() {
python3 - "$INPUT_DIR" "$RES_DIR" "$BATCH_FILE" "$REGION_MODE" <<'PY'
import difflib
import re
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

input_dir = Path(sys.argv[1])
res_dir = Path(sys.argv[2])
batch_file = Path(sys.argv[3])
region_mode = sys.argv[4].strip().lower()
if region_mode not in ("none", "imports", "all"):
    print(f"Warning: unknown REGION_MODE '{region_mode}', defaulting to 'none'.", file=sys.stderr)
    region_mode = "none"

REGION_DB = {
    "USA": ("the USA", "NTSC-U"),
    "Canada": ("Canada", "NTSC-U"),
    "Europe": ("Europe", "PAL"),
    "Australia": ("Australia", "PAL"),
    "United Kingdom": ("the UK", "PAL"),
    "UK": ("the UK", "PAL"),
    "Germany": ("Germany", "PAL"),
    "France": ("France", "PAL"),
    "Spain": ("Spain", "PAL"),
    "Italy": ("Italy", "PAL"),
    "Netherlands": ("the Netherlands", "PAL"),
    "Portugal": ("Portugal", "PAL"),
    "Russia": ("Russia", "PAL"),
    "Sweden": ("Sweden", "PAL"),
    "Scandinavia": ("Scandinavia", "PAL"),
    "Japan": ("Japan", "NTSC-J"),
    "Korea": ("Korea", "NTSC-K"),
    "Taiwan": ("Taiwan", "TWN"),
    "China": ("China", "CHN"),
    "Hong Kong": ("Hong Kong", "NTSC-J"),
    "Brazil": ("Brazil", "NTSC-U"),
    "Latin America": ("Latin America", "NTSC-U"),
    "Asia": ("Asia", ""),
    "World": (None, ""),
}
REGION_LOOKUP = {k.lower(): v for k, v in REGION_DB.items()}

def read_png_size(path: Path):
    try:
        with path.open("rb") as fh:
            header = fh.read(24)
        if len(header) == 24 and header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR":
            return struct.unpack(">II", header[16:24])
    except OSError:
        pass
    return 0, 0

def calc_crop(w: int, h: int):
    if w <= 0 or h <= 0:
        return "", "UNKNOWN"
    # Single 3DS top screen is 5:3 (ratio ~1.667); dual stacked is 5:6 (ratio ~0.833)
    if (w / h) < 1.25:
        top_h = min(h, max(1, round(w * 3 / 5)))
        return f"{w}x{top_h}+0+0", f"TOP_CROP({w}x{h}->{w}x{top_h})"
    return "", f"SINGLE({w}x{h})"

def normalize(text: str) -> str:
    t = text.strip()
    t = re.sub(r"^(.+?),\s+(The|A|An)(\s*(?:-\s*|:).*)?$", r"\2 \1\3", t, flags=re.IGNORECASE)
    t = t.replace(" - ", ": ")
    t = re.sub(r"[™®©]", "", t)
    t = t.lower().replace("&", "and")
    t = re.sub(r"[^a-z0-9]+", " ", t)
    return re.sub(r"\s+", " ", t).strip()

def load_gametdb(res_path: Path):
    xml_path = res_path / "3dstdb.xml"
    db = {}
    if not xml_path.is_file():
        return db

    print("Loading 3dstdb.xml...", file=sys.stderr, flush=True)
    root = ET.parse(xml_path).getroot()
    for game in root.findall("game"):
        region_el = game.find("region")
        region = (region_el.text or "").strip().upper() if region_el is not None else ""

        date_el = game.find("date")
        year = (date_el.get("year") or "").strip() if date_el is not None else ""
        if not re.fullmatch(r"\d{4}", year):
            year = ""

        names = set()
        if game.get("name"):
            names.add(re.split(r"\s*\(", game.get("name"), maxsplit=1)[0].strip())
        for loc in game.findall("locale"):
            if (loc.get("lang") or "").upper() in ("EN", "US", ""):
                title_el = loc.find("title")
                if title_el is not None and title_el.text:
                    names.add(title_el.text.strip())

        for n in names:
            key = normalize(n)
            if key:
                db.setdefault(key, []).append({"region": region, "year": year})
    print(f"Indexed {len(db)} normalized title(s) from 3dstdb.xml.", file=sys.stderr, flush=True)
    return db

def pick_entry(entries, preferred_region: str):
    if not entries:
        return None
    scored = []
    for e in entries:
        reg_match = 1 if (preferred_region and preferred_region in e["region"]) else 0
        has_year = 1 if e["year"] else 0
        scored.append((has_year, reg_match, e))
    scored.sort(key=lambda x: (x[0], x[1]), reverse=True)
    return scored[0][2]

def detect_region(tags, mode: str):
    found_places = []
    pref_reg = ""
    seen = set()
    has_usa_or_world = False

    for tag in tags:
        parts = [part.strip().lower() for part in tag.split(",")]
        # Only treat parenthetical as a location tag if every piece is a known region/country
        if parts and all(p in REGION_LOOKUP for p in parts):
            for p in parts:
                display, reg_code = REGION_LOOKUP[p]
                if not pref_reg and reg_code:
                    pref_reg = reg_code
                if p in ("usa", "world"):
                    has_usa_or_world = True
                if display is not None and display not in seen:
                    seen.add(display)
                    found_places.append(display)

    if mode == "none":
        return "Released:", pref_reg
    if mode == "imports" and (not found_places or has_usa_or_world):
        return "Released:", pref_reg
    if not found_places:
        return "Released:", pref_reg
    if len(found_places) == 1:
        return f"Released in {found_places[0]}:", pref_reg
    if len(found_places) == 2:
        return f"Released in {found_places[0]} and {found_places[1]}:", pref_reg
    return "Released in " + ", ".join(found_places[:-1]) + f", and {found_places[-1]}:", pref_reg

CUTOFF = 0.86
db = load_gametdb(res_dir)
keys_by_len = {}
for k in db:
    keys_by_len.setdefault(len(k), []).append(k)

fuzzy_cache = {}
def lookup(norm_key: str, pref_reg: str):
    if not db:
        return None, "NO_DB"
    if norm_key in db:
        entry = pick_entry(db[norm_key], pref_reg)
        return entry, ("EXACT" if (entry and entry["year"]) else "EXACT_NO_YEAR")
    if norm_key in fuzzy_cache:
        matched_key = fuzzy_cache[norm_key]
    else:
        L = len(norm_key)
        cands = []
        if L > 0:
            min_l = int(L * CUTOFF / (2.0 - CUTOFF))
            max_l = int(L * (2.0 - CUTOFF) / CUTOFF) + 1
            for klen in range(min_l, max_l + 1):
                cands.extend(keys_by_len.get(klen, ()))
        hits = difflib.get_close_matches(norm_key, cands, n=1, cutoff=CUTOFF)
        matched_key = hits[0] if hits else None
        fuzzy_cache[norm_key] = matched_key

    if matched_key:
        entry = pick_entry(db[matched_key], pref_reg)
        return entry, (f"FUZZY({matched_key})" if (entry and entry["year"]) else f"FUZZY_NO_YEAR({matched_key})")
    return None, "UNMATCHED"

pngs = sorted(p for p in input_dir.iterdir() if p.is_file() and p.suffix.lower() == ".png")
total = len(pngs)
print(f"Scanning {total} PNG file(s) in {input_dir}...", file=sys.stderr, flush=True)

with batch_file.open("w", encoding="utf-8") as out:
    for idx, p in enumerate(pngs, 1):
        stem = p.stem
        title = re.split(r"\s*\(", stem, maxsplit=1)[0].strip().lstrip("@")
        tags = [t.strip() for t in re.findall(r"\(([^)]+)\)", stem)]
        rel_label, pref_reg = detect_region(tags, region_mode)

        w, h = read_png_size(p)
        crop_geom, crop_info = calc_crop(w, h)

        entry, status = lookup(normalize(title), pref_reg)
        year = entry["year"] if entry else ""

        for field in (str(p), title, rel_label, year, crop_geom, crop_info, status):
            out.write(field + "\0")

        if idx % 100 == 0 or idx == total:
            print(f"  Matched {idx}/{total}...", file=sys.stderr, flush=True)
PY
}

parse_batch

total_nulls="$(tr -cd '\0' < "$BATCH_FILE" | wc -c)"
total=$((total_nulls / 7))
if (( total == 0 )); then
    echo "No PNG files found in $INPUT_DIR."
    exit 0
fi

count=0
unmatched=0
cropped=0

while IFS= read -r -d '' img \
   && IFS= read -r -d '' title \
   && IFS= read -r -d '' rel_label \
   && IFS= read -r -d '' year \
   && IFS= read -r -d '' crop_geom \
   && IFS= read -r -d '' crop_info \
   && IFS= read -r -d '' status; do

    count=$((count + 1))
    stem="$(basename "${img%.*}")"
    safe_dir="$(printf '%s' "$stem" | sed -E 's/[\\\/:*?"<>|]+/_/g')"
    out_meta="$OUT_DIR/$safe_dir/meta"
    mkdir -p "$out_meta"

    # Fallback dimension check if a file wasn't a standard PNG header
    if [[ "$crop_info" == "UNKNOWN" ]]; then
        read -r img_w img_h <<< "$($IDENTIFY -format '%w %h' "$img" 2>/dev/null || echo '0 0')"
        if [[ "$img_w" =~ ^[0-9]+$ && "$img_h" =~ ^[0-9]+$ ]] && (( img_w > 0 && img_h > 0 && img_w * 100 < img_h * 125 )); then
            top_h=$(( (img_w * 3 + 2) / 5 ))
            (( top_h > img_h )) && top_h="$img_h"
            crop_geom="${img_w}x${top_h}+0+0"
            crop_info="TOP_CROP(${img_w}x${img_h}->${img_w}x${top_h})"
        else
            crop_geom=""
            crop_info="SINGLE(${img_w}x${img_h})"
        fi
    fi

    [[ "$crop_info" == TOP_CROP* ]] && cropped=$((cropped + 1))
    [[ "$status" == UNMATCHED* || "$status" == *NO_YEAR* ]] && unmatched=$((unmatched + 1))

    printf '[%d/%d] %s -> %s (%s | %s)\n' "$count" "$total" "$title" "${year:-no year}" "$crop_info" "$status"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$stem" "$title" "$rel_label" "$year" "$crop_info" "$status" >> "$REPORT_FILE"

    tv_tmp="$TMP_DIR/tv.png"
    final_tv="$TMP_DIR/final_tv.png"
    final_drc="$TMP_DIR/final_drc.png"
    t_title="$TMP_DIR/t_title.png"
    t_rel="$TMP_DIR/t_rel.png"
    rm -f "$tv_tmp" "$final_tv" "$final_drc" "$t_title" "$t_rel"

    # 1. If dual-screen stacked, crop top 5:3 screen anchored from top edge (North) downward
    crop_args=()
    if [[ -n "$crop_geom" ]]; then
        crop_args=(-gravity North -crop "$crop_geom" +repage)
    fi

    "$IM" "$img" "${crop_args[@]+"${crop_args[@]}"}" \
        -filter Lanczos -resize 500x300^ -gravity center -extent 500x300 \
        -gravity NorthWest -alpha opaque \
        \( +clone -alpha extract \
            -draw 'fill black polygon 0,0 0,10 10,0 fill white circle 10,10 10,0' \
            \( +clone -flip \) -compose Multiply -composite \
            \( +clone -flop \) -compose Multiply -composite \
        \) -alpha off -compose CopyOpacity -composite "$tv_tmp"

    # 2. Composite everything onto a temporary lossless PNG first (avoids alpha/TGA drift across steps)
    "$IM" -size 1280x720 xc:none \
        "$tv_tmp" -geometry +121+252 -compose Over -composite \
        "$RES_DIR/bootTvTex-3DS.png" -geometry +0+0 -compose Over -composite \
        "$final_tv"

    # 3. Render & composite dynamically sized title centered at y=375 (PAD1 border on output)
    if [[ -n "$title" ]]; then
        fit_and_render_title "$RES_DIR/Rodin-B.otf" "$title" "$t_title"
        read -r tw th <<< "$($IDENTIFY -format '%w %h' "$t_title")"
        title_x=$(( TEXT_LEFT_X - PAD1 ))
        title_y=$(( TITLE_CENTER_Y - (th / 2) ))
        min_title_y=$(( TITLE_MIN_TOP - PAD1 ))
        if (( title_y < min_title_y )); then
            title_y="$min_title_y"
        fi
        "$IM" "$final_tv" "$t_title" -geometry "+${title_x}+${title_y}" -compose Over -composite "$final_tv"
    fi

    # 4. Render & composite crisp 31pt release line locked to visible top y=458 (PAD1 border on output)
    if [[ -n "$year" ]]; then
        render_vc_text "$RES_DIR/Rodin-DB.otf" "$rel_label $year" "$t_rel" 124 $(( TITLE_MAX_W * 4 )) "#0C0C0C" "caption" 0
        rel_x=$(( TEXT_LEFT_X - PAD1 ))
        rel_y=$(( REL_TOP_Y - PAD1 ))
        "$IM" "$final_tv" "$t_rel" -geometry "+${rel_x}+${rel_y}" -compose Over -composite "$final_tv"
    fi

    # 5. Flatten once to opaque 8-bit sRGB PNG (ready for repo storage and exact TGA conversion)
    "$IM" "$final_tv" \
        -colorspace sRGB -background white -alpha remove -alpha off -depth 8 -type TrueColor \
        "$final_tv"

    if [[ "$OUT_FORMAT" == "png" || "$OUT_FORMAT" == "both" ]]; then
        cp -f "$final_tv" "$out_meta/bootTvTex.png"
    fi
    if [[ "$OUT_FORMAT" == "tga" || "$OUT_FORMAT" == "both" ]]; then
        export_wiiu_tga24 "$final_tv" "$out_meta/bootTvTex.tga" 1280 720
    fi

    # 6. Optional GamePad banner downscale (run with MAKE_DRC=1 to enable)
    if [[ "$MAKE_DRC" == "1" ]]; then
        "$IM" "$final_tv" -filter Lanczos -resize 854x480\! \
            -colorspace sRGB -background white -alpha remove -alpha off -depth 8 -type TrueColor \
            "$final_drc"
        if [[ "$OUT_FORMAT" == "png" || "$OUT_FORMAT" == "both" ]]; then
            cp -f "$final_drc" "$out_meta/bootDrcTex.png"
        fi
        if [[ "$OUT_FORMAT" == "tga" || "$OUT_FORMAT" == "both" ]]; then
            export_wiiu_tga24 "$final_drc" "$out_meta/bootDrcTex.tga" 854 480
        fi
    fi
done < "$BATCH_FILE"

printf '\nDone: %d banner(s) built in %s [format=%s] (%d dual-screen top-cropped)\n' "$count" "$OUT_DIR" "$OUT_FORMAT" "$cropped"
printf 'Report: %s (%d missing/unmatched year)\n' "$REPORT_FILE" "$unmatched"
