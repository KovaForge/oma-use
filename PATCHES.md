# Our patches on oma-use

Base: upstream `main` @ `6b9e6ad` (upstream had no release tag when the fork was created).
Our branch: `fork/main`. Installed version: `0.3.0+kovaforge.2`.
Check this list against the branch: `git log --no-merges upstream/main..fork/main`.

| # | Where | What was wrong | Our issue | Commits | Upstream |
|---|---|---|---|---|---|
| 1 | `install.sh` | The installer always created `~/.agents/skills/oma-use` and symlinked it into every agent-harness skill dir it found (`~/.claude`, `~/.codex`, `~/.gemini`, `~/.config/opencode`) without asking. | KovaForge installs the CLI only; a shared host must not have unrelated tools' config rewritten by a dependency installer. | `30bbb82` | Proposed upstream (opt-in skills) |
| 2 | `bin/oma-use-bg`, `lib/oma-use-ocr.py` | Targeting was AT-SPI2 only (`--name`/`--ref`). GPUI apps (ShareX Rust) expose no accessibility tree, so there was no way to find or click a visible label. | ShareX Rust UI testing on this host. | `c778357` | Proposed upstream (new feature) |

## Details

### 1. Opt-in skill installation (`30bbb82`)
- **Before:** `./install.sh` always installed the agent skill and symlinked it into every harness skill directory present on the machine.
- **Now:** the default install is CLI + libraries only. `--install-skills` opts back into the upstream behaviour; `--no-skills` is accepted for explicitness. The installer also installs from this fork by default so the installed copy matches the patches.
- **Tests:** `test/run.sh` section 5 — default install asserts no skill dir and no symlinks; `--no-skills` asserts the same; `--install-skills` asserts the skill and links exist; unknown flags are rejected; `--help` documents the new flags.
- **Watch on next upgrade:** `# FORK PATCH: 1` markers in `install.sh` and `test/run.sh`.

### 2. OCR text targeting for GPUI / non-AT-SPI2 apps (`c778357`)
- **Before:** `oma-use bg click --name` and `oma-use bg wait --name` relied on the AT-SPI2 accessibility tree. GPUI apps (ShareX Rust) publish no accessibility tree, so those commands could not find anything.
- **Now:** new `lib/oma-use-ocr.py` parses `tesseract` TSV output into words, lines and phrases with bounding boxes and centre coordinates (auto-inverting dark UIs for better recognition). `oma-use bg ocr` (alias `find-text`) lists matches, `oma-use bg click --ocr <text>` clicks the centre of a match, and `oma-use bg wait --ocr <text>` polls until the text appears. AT-SPI2 `--name`/`--ref` behaviour is unchanged.
- **Tests:** `test/run.sh` section 7 — TSV parser and phrase matcher unit tests plus a synthetic PNG end-to-end OCR run. Live-verified on ShareX Rust 22.4 Dev (`click --ocr 'Settings'` → `wait --ocr 'General'`).
- **Watch on next upgrade:** new file `lib/oma-use-ocr.py` (no upstream file surgery beyond `# FORK PATCH: 2` markers in `bin/oma-use-bg`).

## Investigated & Deferred

### Standalone headless Hyprland backend (`--compositor hyprland`)
- Tested on Hyprland 0.57.2 / Aquamarine 0.16.0 (three approaches):
  1. Standalone `AQ_BACKENDS=headless` — Aquamarine 0.16.0 has no `AQ_BACKENDS` env selector; with `WAYLAND_DISPLAY` unset, Hyprland attempts DRM and aborts (`CBackend::create() failed!`) because the live desktop owns DRM master.
  2. Nested inside headless `sway` (default or GPU-backed via `WLR_RENDER_DRM_DEVICE=/dev/dri/renderD128`) — fails with `invalid version for global xdg_wm_base: expected at most 5, got 6` because Aquamarine 0.16.0 requires `xdg_wm_base` v6 while Arch's `sway` exposes v5.
- **Result:** `oma-use bg` continues using headless `sway` (GPU-accelerated `gles2` + `wlr-screencopy`, which ShareX Rust's `sharex-capture` supports directly). Real `xdg-desktop-portal-hyprland` / PipeWire screen-recording tests should use `oma-use` live mode (or a live Hyprland headless output via `hyprctl output create headless`).

Drop a patch when an upstream release has it. Drop the fork when none is left.
