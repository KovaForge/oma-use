#!/usr/bin/env bash
# Automated test suite for oma-use (runs cleanly offline & in CI with mocked Wayland/Hyprland tools)

set -euo pipefail

REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

PASS=0
assert_eq() {
  local label="$1" actual="$2" expected="$3"
  if [[ $actual != "$expected" ]]; then
    echo "FAIL [$label]: expected '$expected', got '$actual'" >&2
    exit 1
  fi
  (( ++PASS ))
}
assert_contains() {
  local label="$1" hay="$2" needle="$3"
  if [[ $hay != *"$needle"* ]]; then
    echo "FAIL [$label]: expected output to contain '$needle'" >&2
    echo "Output was: $hay" >&2
    exit 1
  fi
  (( ++PASS ))
}

echo "=== 1. Syntax check (bash -n & py_compile) ==="
bash -n "$REPO_DIR"/bin/oma-use "$REPO_DIR"/bin/oma-use-bg "$REPO_DIR"/bin/omarchy-hyprland-window-* \
  "$REPO_DIR"/lib/oma-use-hypr.sh "$REPO_DIR"/install.sh "$REPO_DIR"/uninstall.sh "$REPO_DIR"/test/run.sh
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$REPO_DIR"/lib/oma-use-bg-pointer.py
(( ++PASS ))

echo "=== 2. Build mock Wayland/Hyprland/Omarchy toolchain ==="
MOCK="$TMP/mockbin"
mkdir -p "$MOCK" "$TMP/omarchy/default/hypr/bindings"

cat >"$TMP/omarchy/default/hypr/bindings/tiling.lua" <<'LUA'
o.bind("SUPER + J", "Toggle window split", hl.dsp.layout("togglesplit"))
o.bind("SUPER + SHIFT + LEFT", "Swap window left", hl.dsp.window.swap({ direction = "l" }))
LUA

cat >"$MOCK/hyprctl" <<'MOCK'
#!/bin/bash
LOG="${MOCK_LOG:?}"
MODE="${MOCK_MODE:-lua}"
case "$1" in
  version)
    echo "Hyprland 0.57.2"
    exit 0 ;;
  eval)
    [[ $MODE == "lua" ]] && { echo "ok"; exit 0; } || exit 1 ;;
  monitors)
    echo '[{"name":"HDMI-A-1","width":3440,"height":1440,"scale":1.0,"focused":true,"activeWorkspace":{"id":3}}]'
    exit 0 ;;
  activeworkspace)
    echo '{"id":3,"name":"3","monitor":"HDMI-A-1","windows":3}'
    exit 0 ;;
  workspaces)
    echo '[{"id":1,"name":"1","monitor":"HDMI-A-1","windows":1},{"id":3,"name":"3","monitor":"HDMI-A-1","windows":3}]'
    exit 0 ;;
  activewindow)
    echo '{"address":"0x3333"}'
    exit 0 ;;
  cursorpos)
    echo '{"x":1200,"y":640}'
    exit 0 ;;
  getoption)
    echo '{"str":"dwindle","set":true}'
    exit 0 ;;
  clients)
    if [[ -f ${MOCK_EXTRA_CLIENT:-/nonexistent} ]]; then
      cat <<'JSON'
[
  {"address":"0x1111","workspace":{"id":3,"name":"3"},"monitor":0,"at":[0,0],"size":[800,1400],"class":"brave","title":"Browser","floating":false,"pinned":false,"fullscreen":0,"pid":10},
  {"address":"0x2222","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,0],"size":[800,700],"class":"foot","title":"Term 1","floating":false,"pinned":false,"fullscreen":0,"pid":11},
  {"address":"0x3333","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,700],"size":[800,700],"class":"foot","title":"Term 2","floating":false,"pinned":false,"fullscreen":0,"pid":12},
  {"address":"0x4444","workspace":{"id":3,"name":"3"},"monitor":0,"at":[1600,0],"size":[800,1400],"class":"btop","title":"btop","floating":false,"pinned":false,"fullscreen":0,"pid":13}
]
JSON
    else
      cat <<'JSON'
[
  {"address":"0x1111","workspace":{"id":3,"name":"3"},"monitor":0,"at":[0,0],"size":[800,1400],"class":"brave","title":"Browser","floating":false,"pinned":false,"fullscreen":0,"pid":10},
  {"address":"0x2222","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,0],"size":[800,700],"class":"foot","title":"Term 1","floating":false,"pinned":false,"fullscreen":0,"pid":11},
  {"address":"0x3333","workspace":{"id":3,"name":"3"},"monitor":0,"at":[800,700],"size":[800,700],"class":"foot","title":"Term 2","floating":false,"pinned":false,"fullscreen":0,"pid":12}
]
JSON
    fi
    exit 0 ;;
  dispatch)
    shift
    if [[ $MODE == "legacy" && $1 == hl.dsp.* ]]; then
      exit 1
    fi
    printf 'dispatch %s\n' "$*" >>"$LOG"
    if [[ $* == *exec* && -n ${MOCK_EXTRA_CLIENT:-} ]]; then
      touch "$MOCK_EXTRA_CLIENT"
    fi
    echo "ok"
    exit 0 ;;
  --batch)
    payload="$2"
    if [[ $MODE == "legacy" && $payload == *hl.dsp.* ]]; then
      echo "lua not supported"
      exit 0
    fi
    printf 'batch %s\n' "$payload" >>"$LOG"
    n=$(awk -F' ; ' '{print NF}' <<<"$payload")
    for (( i=0; i<n; i++ )); do echo "ok"; done
    exit 0 ;;
esac
exit 1
MOCK

cat >"$MOCK/grim" <<'MOCK'
#!/bin/bash
printf 'grim %s\n' "$*" >>"${MOCK_LOG:?}"
out="${@: -1}"
printf '\x89PNG\r\n\x1a\nMOCKPNG' >"$out"
MOCK

cat >"$MOCK/wtype" <<'MOCK'
#!/bin/bash
printf 'wtype %s\n' "$*" >>"${MOCK_LOG:?}"
MOCK

cat >"$MOCK/wl-copy" <<'MOCK'
#!/bin/bash
cat >"${MOCK_CLIP:?}"
MOCK

cat >"$MOCK/wl-paste" <<'MOCK'
#!/bin/bash
cat "${MOCK_CLIP:?}"
MOCK

cat >"$MOCK/omarchy" <<'MOCK'
#!/bin/bash
if [[ $1 == "commands" && $2 == "--json" ]]; then
  echo '{"commands":[{"route":"omarchy capture screenrecording","summary":"Start or stop screen recording","args":"[--fullscreen]","aliases":["omarchy screenrecord"]},{"route":"omarchy theme set","summary":"Apply a theme","args":"<name>","aliases":[]}]}'
  exit 0
elif [[ $1 == "capture" && $2 == "screenrecording" && $3 == "--status" ]]; then
  exit 1
fi
exit 0
MOCK

chmod +x "$MOCK"/*

export PATH="$MOCK:$REPO_DIR/bin:/usr/bin:/bin"
export OMARCHY_PATH="$TMP/omarchy"
export MOCK_CLIP="$TMP/clip.txt"
export MOCK_EXTRA_CLIENT="$TMP/extra-client.flag"

echo "=== 3. Test Lua mode across all commands ==="
export MOCK_LOG="$TMP/lua.log"
export MOCK_MODE="lua"
: >"$MOCK_LOG"

state_json=$(oma-use state --json)
assert_eq "state.layout" "$(jq -r '.layout' <<<"$state_json")" "dwindle"
assert_eq "state.windows.len" "$(jq '.windows | length' <<<"$state_json")" "3"
assert_eq "state.cursor.x" "$(jq '.cursor.x' <<<"$state_json")" "1200"

ws_json=$(oma-use workspace list --json)
assert_eq "ws.len" "$(jq 'length' <<<"$ws_json")" "2"

oma-use workspace focus next
oma-use window float on 0x2222
oma-use window fullscreen maximize 0x2222
oma-use window close 0x2222
oma-use window split 0x2222
oma-use window move left 0x2222
oma-use window swap down 0x2222
oma-use window resize -100 +50 0x2222
oma-use batch "split 0x1111" "split 0x2222" "swap r 0x2222" "resize 120 0 0x1111"

# Error guard: bad address in batch must emit zero dispatches
before=$(wc -l <"$MOCK_LOG")
if oma-use batch "split 0x1111" "move l 0x9999" 2>/dev/null; then echo "FAIL: bad batch succeeded" >&2; exit 1; fi
if oma-use window split 0x9999 2>/dev/null; then echo "FAIL: bad split succeeded" >&2; exit 1; fi
if oma-use window resize bad 10 2>/dev/null; then echo "FAIL: bad resize succeeded" >&2; exit 1; fi
after=$(wc -l <"$MOCK_LOG")
assert_eq "error-guard-no-dispatch" "$after" "$before"

# Shot (monitor, window, region)
shot_path=$(oma-use shot --window 0x2222 --out "$TMP/win.png")
assert_eq "shot.path" "$shot_path" "$TMP/win.png"
[[ -s "$TMP/win.png" ]] || { echo "FAIL: shot file missing" >&2; exit 1; }
assert_contains "shot.geom" "$(cat "$MOCK_LOG")" "grim -g 800,0 800x700 $TMP/win.png"

# Launch + --wait
rm -f "$MOCK_EXTRA_CLIENT"
launched=$(oma-use launch --wait --timeout 2 --json "btop")
assert_eq "launch.addr" "$(jq -r '.address' <<<"$launched")" "0x4444"
rm -f "$MOCK_EXTRA_CLIENT"

# Key + Type + Cursor + Clip
oma-use key ctrl+r --window 0x1111
oma-use type --window 0x2222 "hello omarchy"
assert_eq "cursor.pos" "$(oma-use cursor pos)" "1200,640"
oma-use cursor move 500 400
oma-use clip set "oma-use-clip"
assert_eq "clip.roundtrip" "$(oma-use clip get)" "oma-use-clip"

# Find (live commands + bindings)
find_json=$(oma-use find screenrecord --json)
assert_eq "find.commands" "$(jq '.commands | length' <<<"$find_json")" "1"
find_bind=$(oma-use find togglesplit --json)
assert_eq "find.bindings" "$(jq '.bindings | length' <<<"$find_bind")" "1"

# Doctor
doc_json=$(oma-use doctor --json)
assert_eq "doctor.lua" "$(jq -r '.hyprlandLua' <<<"$doc_json")" "true"

lua_log=$(cat "$MOCK_LOG")
assert_contains "lua.batch" "$lua_log" 'hl.dsp.layout("togglesplit")'
assert_contains "lua.key.down" "$lua_log" 'hl.dsp.send_key_state({ mods = "CTRL", key = "r", state = "down", window = "address:0x1111" })'
assert_contains "lua.key.up" "$lua_log" 'hl.dsp.send_key_state({ mods = "CTRL", key = "r", state = "up", window = "address:0x1111" })'
assert_contains "lua.wtype" "$lua_log" 'wtype -- hello omarchy'

echo "=== 4. Test Legacy Hyprland fallback mode ==="
export MOCK_LOG="$TMP/legacy.log"
export MOCK_MODE="legacy"
: >"$MOCK_LOG"

oma-use workspace focus 3
oma-use window split 0x2222
oma-use batch "split 0x1111" "move l 0x2222" "resize -50 25 0x1111"
oma-use window float off 0x2222
oma-use cursor move 100 200

leg_log=$(cat "$MOCK_LOG")
assert_contains "legacy.ws" "$leg_log" "dispatch workspace 3"
assert_contains "legacy.batch" "$leg_log" "batch dispatch focuswindow address:0x1111 ; dispatch layoutmsg togglesplit ; dispatch focuswindow address:0x2222 ; dispatch movewindow l ; dispatch focuswindow address:0x1111 ; dispatch resizeactive -50 25 ; dispatch focuswindow address:0x3333"
assert_contains "legacy.float" "$leg_log" "dispatch settiled address:0x2222"
assert_contains "legacy.cursor" "$leg_log" "dispatch movecursor 100 200"

echo "=== 5. Test install.sh & uninstall.sh in isolated HOME ==="
FAKE_HOME="$TMP/home"
mkdir -p "$FAKE_HOME/.claude/skills" "$FAKE_HOME/.codex/skills"
HOME="$FAKE_HOME" "$REPO_DIR/install.sh" >/dev/null
[[ -x "$FAKE_HOME/.local/bin/oma-use" ]] || { echo "FAIL: oma-use not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/bin/oma-use-bg" ]] || { echo "FAIL: oma-use-bg not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/bin/omarchy-hyprland-window-batch" ]] || { echo "FAIL: window-batch not installed" >&2; exit 1; }
[[ -r "$FAKE_HOME/.local/lib/oma-use/oma-use-hypr.sh" ]] || { echo "FAIL: lib not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/lib/oma-use/oma-use-bg-pointer.py" ]] || { echo "FAIL: bg pointer helper not installed" >&2; exit 1; }
[[ -x "$FAKE_HOME/.local/lib/oma-use/oma-use-a11y.py" ]] || { echo "FAIL: a11y helper not installed" >&2; exit 1; }
# FORK PATCH: 1 — the default install is CLI + libs only; it must not touch skill dirs.
[[ ! -e "$FAKE_HOME/.agents/skills/oma-use" ]] || { echo "FAIL: default install created the skill dir" >&2; exit 1; }
[[ ! -e "$FAKE_HOME/.claude/skills/oma-use" ]] || { echo "FAIL: default install linked the claude skill" >&2; exit 1; }
[[ ! -e "$FAKE_HOME/.codex/skills/oma-use" ]] || { echo "FAIL: default install linked the codex skill" >&2; exit 1; }
HOME="$FAKE_HOME" "$FAKE_HOME/.local/bin/oma-use" version | grep -q '^oma-use '
(( ++PASS ))

# FORK PATCH: 1 — --no-skills behaves exactly like the default.
FAKE_HOME_NOSKILL="$TMP/home-noskills"
mkdir -p "$FAKE_HOME_NOSKILL/.claude/skills"
HOME="$FAKE_HOME_NOSKILL" "$REPO_DIR/install.sh" --no-skills >/dev/null
[[ ! -e "$FAKE_HOME_NOSKILL/.agents/skills/oma-use" ]] || { echo "FAIL: --no-skills installed the skill" >&2; exit 1; }
[[ ! -e "$FAKE_HOME_NOSKILL/.claude/skills/oma-use" ]] || { echo "FAIL: --no-skills linked the skill" >&2; exit 1; }
(( ++PASS ))

# FORK PATCH: 1 — --install-skills installs the skill and links it into harness dirs.
FAKE_HOME_SKILL="$TMP/home-skills"
mkdir -p "$FAKE_HOME_SKILL/.claude/skills" "$FAKE_HOME_SKILL/.codex/skills"
HOME="$FAKE_HOME_SKILL" "$REPO_DIR/install.sh" --install-skills >/dev/null
[[ -r "$FAKE_HOME_SKILL/.agents/skills/oma-use/SKILL.md" ]] || { echo "FAIL: skill not installed with --install-skills" >&2; exit 1; }
[[ -L "$FAKE_HOME_SKILL/.claude/skills/oma-use" ]] || { echo "FAIL: claude skill link missing" >&2; exit 1; }
[[ -L "$FAKE_HOME_SKILL/.codex/skills/oma-use" ]] || { echo "FAIL: codex skill link missing" >&2; exit 1; }
(( ++PASS ))

# FORK PATCH: 1 — unknown flags are rejected and --help documents the new flags.
if HOME="$FAKE_HOME" "$REPO_DIR/install.sh" --bogus-flag >/dev/null 2>&1; then
  echo "FAIL: unknown install flag was accepted" >&2; exit 1
fi
(( ++PASS ))
HOME="$FAKE_HOME" "$REPO_DIR/install.sh" --help 2>&1 | grep -q -- '--install-skills' || { echo "FAIL: --help does not mention --install-skills" >&2; exit 1; }
(( ++PASS ))

HOME="$FAKE_HOME" "$REPO_DIR/uninstall.sh" >/dev/null
[[ ! -e "$FAKE_HOME/.local/bin/oma-use" ]] || { echo "FAIL: oma-use not removed" >&2; exit 1; }
[[ ! -e "$FAKE_HOME/.claude/skills/oma-use" ]] || { echo "FAIL: claude skill link not removed" >&2; exit 1; }
(( ++PASS ))

echo "=== 6. Test v0.2 a11y ref resolution & annotation helpers ==="
python3 -m py_compile "$REPO_DIR/lib/oma-use-a11y.py"
REFS_SAMPLE="$TMP/refs.json"
cat >"$REFS_SAMPLE" <<'JSON'
[
  {"ref": 1, "role": "link", "raw_role": "link", "name": "Manual", "cx": 200, "cy": 40, "box": [160, 24, 80, 32], "app": "Chromium"},
  {"ref": 2, "role": "button", "raw_role": "push button", "name": "Get Omarchy", "cx": 640, "cy": 500, "box": [540, 480, 200, 40], "app": "Chromium"}
]
JSON
res_ref=$(python3 "$REPO_DIR/lib/oma-use-a11y.py" resolve --refs-file "$REFS_SAMPLE" --ref 2)
assert_eq "a11y.resolve.ref" "$(jq -r '.name' <<<"$res_ref")" "Get Omarchy"
assert_eq "a11y.resolve.cx" "$(jq -r '.cx' <<<"$res_ref")" "640"
if python3 -c "import PIL" 2>/dev/null; then
  python3 -c "from PIL import Image; Image.new('RGB', (800, 600), (15, 20, 30)).save('$TMP/base.png')"
  python3 "$REPO_DIR/lib/oma-use-a11y.py" annotate --in "$TMP/base.png" --out "$TMP/ann.png" --grid 200 --refs-file "$REFS_SAMPLE" --backend pil
  [[ -s "$TMP/ann.png" ]] || { echo "FAIL: annotated png (pil) missing" >&2; exit 1; }
  (( ++PASS ))
  if command -v magick >/dev/null 2>&1; then
    python3 "$REPO_DIR/lib/oma-use-a11y.py" annotate --in "$TMP/base.png" --out "$TMP/ann-magick.png" --grid 200 --refs-file "$REFS_SAMPLE" --backend magick
    [[ -s "$TMP/ann-magick.png" ]] || { echo "FAIL: annotated png (magick) missing" >&2; exit 1; }
    (( ++PASS ))
  fi
fi

echo "=== 7. FORK PATCH: 2 — OCR text targeting (TSV parser, matcher, end-to-end) ==="
REPO_DIR="$REPO_DIR" python3 - <<'PYEOF'
import importlib.util
import os

spec = importlib.util.spec_from_file_location(
    "oma_ocr", os.path.join(os.environ["REPO_DIR"], "lib", "oma-use-ocr.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def word(text, x, y, w=40, h=20, line=1, conf=95.0):
    return {"text": text, "norm": mod.normalize(text), "conf": conf, "block": 1, "par": 1,
            "line": line, "word": 0, "box": [x, y, w, h], "cx": x + w // 2, "cy": y + h // 2}


words = [word("Recent", 10, 100), word("Captures", 60, 100),
         word("Save", 10, 200, line=2), word("As", 60, 200, line=2)]

m = mod.find_matches(words, "save")
assert m and m[0]["match_type"] == "word", m
assert (m[0]["cx"], m[0]["cy"]) == (30, 210), m

m = mod.find_matches(words, "recent captures")
assert m and m[0]["match_type"] == "phrase", m
assert (m[0]["cx"], m[0]["cy"]) == (55, 110), m

m = mod.find_matches(words, "captur")
assert m and m[0]["match_type"] == "substring", m

assert not mod.find_matches(words, "nothing here")
assert mod.normalize("Save  As!") == "save as"
assert mod.normalize("") == ""

lines = mod.group_lines(words)
assert len(lines) == 2, lines
assert lines[0]["text"] == "Recent Captures", lines[0]

print("ocr-unit-ok")
PYEOF
(( ++PASS ))

if command -v tesseract >/dev/null 2>&1 && command -v magick >/dev/null 2>&1; then
  OCR_FONT=$(magick -list font 2>/dev/null | grep -i 'Font:' | sed 's/^ *Font: //' | sed -n '1p' || true)
  if [[ -n $OCR_FONT ]]; then
    magick -size 400x200 xc:white -font "$OCR_FONT" -pointsize 40 -fill black -annotate +20+90 "Oma Target" "$TMP/ocr-e2e.png"
    ocr_res=$(python3 "$REPO_DIR/lib/oma-use-ocr.py" find --image "$TMP/ocr-e2e.png" --query "Target" --json)
    ocr_cnt=$(jq '.matches | length' <<<"$ocr_res")
    [[ "$ocr_cnt" -ge 1 ]] || { echo "FAIL: OCR end-to-end found no match" >&2; exit 1; }
    ocr_cx=$(jq -r '.matches[0].cx' <<<"$ocr_res")
    [[ "$ocr_cx" -gt 0 ]] || { echo "FAIL: OCR end-to-end match has no x centre" >&2; exit 1; }
    (( ++PASS ))
  fi
fi

echo "=== 8. FORK PATCH: 3 — headless Hyprland backend & isolated portal ==="
bash -n "$REPO_DIR/lib/oma-use-bg-hyprland.sh"
(( ++PASS ))

# FORK PATCH: 3 — the installer ships the Hyprland backend helper.
FAKE_HOME_HYPR="$TMP/home-hypr"
HOME="$FAKE_HOME_HYPR" "$REPO_DIR/install.sh" >/dev/null
[[ -r "$FAKE_HOME_HYPR/.local/lib/oma-use/oma-use-bg-hyprland.sh" ]] || { echo "FAIL: Hyprland backend helper not installed" >&2; exit 1; }
(( ++PASS ))

# FORK PATCH: 3 — the compositor option is validated and --portal needs Hyprland.
if "$REPO_DIR/bin/oma-use-bg" start --compositor bogus >/dev/null 2>&1; then
  echo "FAIL: an invalid --compositor was accepted" >&2; exit 1
fi
(( ++PASS ))
comp_err=$("$REPO_DIR/bin/oma-use-bg" start --compositor bogus 2>&1 || true)
[[ "$comp_err" == *"Invalid --compositor"* ]] || { echo "FAIL: no error message for an invalid compositor" >&2; exit 1; }
(( ++PASS ))
if "$REPO_DIR/bin/oma-use-bg" start --portal >/dev/null 2>&1; then
  echo "FAIL: --portal was accepted without --compositor hyprland" >&2; exit 1
fi
(( ++PASS ))
portal_err=$("$REPO_DIR/bin/oma-use-bg" start --portal 2>&1 || true)
[[ "$portal_err" == *"--portal is only supported"* ]] || { echo "FAIL: --portal is not rejected for the sway backend" >&2; exit 1; }
(( ++PASS ))
"$REPO_DIR/bin/oma-use-bg" start --help 2>&1 | grep -q -- '--compositor' || { echo "FAIL: start --help does not document --compositor" >&2; exit 1; }
(( ++PASS ))

# FORK PATCH: 3 — the isolated config disables the physical outputs and creates the headless one.
HYPR_CFG="$TMP/hyprland.lua"
# shellcheck source=/dev/null
source "$REPO_DIR/lib/oma-use-bg-hyprland.sh"
hypr_bg_write_config "$HYPR_CFG" 1920 1080 OMA-1 "eDP-1 HDMI-A-1"
grep -q 'output = "eDP-1", disabled = true' "$HYPR_CFG" || { echo "FAIL: physical output not disabled in the isolated config" >&2; exit 1; }
(( ++PASS ))
grep -q 'output = "OMA-1", mode = "1920x1080@60", position = "0x0,0x0", scale = 1' "$HYPR_CFG" || { echo "FAIL: headless output rule missing from the isolated config" >&2; exit 1; }
(( ++PASS ))
assert_eq "hypr.default-output" "$HYPR_BG_DEFAULT_OUTPUT" "OMA-1"

# FORK PATCH: 3 — the Hyprland window list has the same shape as the sway one.
BG_RT_DIR="$TMP" BG_HYPRLAND_SIGNATURE="test-signature"
wjson=$(hypr_bg_windows_json)
assert_eq "hypr.windows.count" "$(jq 'length' <<<"$wjson")" "3"
assert_eq "hypr.windows.id" "$(jq -r '.[0].id' <<<"$wjson")" "0x1111"
assert_eq "hypr.windows.app_id" "$(jq -r '.[0].app_id' <<<"$wjson")" "brave"
assert_eq "hypr.windows.rect" "$(jq -r '.[0].rect | join(" ")' <<<"$wjson")" "0 0 800 1400"
assert_eq "hypr.dims.fallback" "$(BG_OUTPUT_NAME=NOPE hypr_bg_dims)" "1920 1080"

# FORK PATCH: 3 — the accessibility helper knows the Hyprland window source.
python3 "$REPO_DIR/lib/oma-use-a11y.py" tree --help 2>&1 | grep -q -- '--compositor' || { echo "FAIL: a11y helper has no --compositor flag" >&2; exit 1; }
(( ++PASS ))
REPO_DIR="$REPO_DIR" python3 - <<'PYEOF'
import importlib.util
import os

spec = importlib.util.spec_from_file_location(
    "oma_a11y", os.path.join(os.environ["REPO_DIR"], "lib", "oma-use-a11y.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

assert hasattr(mod, "get_hyprland_windows"), "no Hyprland window source"
os.environ.pop("HYPRLAND_INSTANCE_SIGNATURE", None)
assert mod.get_hyprland_windows() == [], "no instance signature must yield no windows"
assert mod.collect_tree.__defaults__[-1] == "sway", "sway must stay the default compositor"
print("a11y-hyprland-ok")
PYEOF
(( ++PASS ))

echo "ALL TESTS PASSED ($PASS assertions)"
