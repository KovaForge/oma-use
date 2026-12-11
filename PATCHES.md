# Our patches on oma-use

Base: upstream `main` @ `6b9e6ad` (upstream had no release tag when the fork was created).
Our branch: `fork/main`. Installed version: `0.3.0+kovaforge.N`.
Check this list against the branch: `git log --no-merges upstream/main..fork/main`.

| # | Where | What was wrong | Our issue | Commits | Upstream |
|---|---|---|---|---|---|
| 1 | `install.sh` | The installer always created `~/.agents/skills/oma-use` and symlinked it into every agent-harness skill dir it found (`~/.claude`, `~/.codex`, `~/.gemini`, `~/.config/opencode`) without asking. | KovaForge installs the CLI only; a shared host must not have unrelated tools' config rewritten by a dependency installer. | `P1` | Proposed upstream (opt-in skills) |
| 2 | `bin/oma-use-bg`, `lib/oma-use-ocr.py` | Targeting was AT-SPI2 only (`--name`/`--ref`). GPUI apps (ShareX Rust) expose no accessibility tree, so there was no way to find or click a visible label. | ShareX Rust UI testing on this host. | `P2` | Proposed upstream (new feature) |
| 3 | `bin/oma-use-bg`, `lib/oma-use-bg-hyprland.sh` | The hidden display was hard-wired to `sway` (`WLR_BACKENDS=headless`); no Hyprland backend existed. | Test ShareX Rust on a Hyprland-only host without installing a second compositor. | `P3` | Proposed upstream (new feature) |

## Details

### 1. Opt-in skill installation
- **Before:** `./install.sh` always installed the agent skill and symlinked it into every harness
  skill directory present on the machine.
- **Now:** the default install is CLI + libraries only. `--install-skills` opts back into the
  upstream behaviour; `--no-skills` is accepted for explicitness. The installer also now installs
  from this fork by default so the installed copy matches the patches.
- **Tests:** `test/run.sh` section 5 — default install asserts no skill dir and no symlinks;
  `--no-skills` asserts the same; `--install-skills` asserts the skill and links exist; unknown
  flags are rejected; `--help` documents the new flags.
- **Watch on next upgrade:** `# FORK PATCH: 1` markers in `install.sh` and `test/run.sh`.

### 2. OCR text targeting for GPUI / non-AT-SPI2 apps
- **Before:** `oma-use bg click --name` and `oma-use bg wait --name` relied on the AT-SPI2
  accessibility tree. GPUI apps (ShareX Rust) publish no accessibility tree, so those commands
  could not find anything.
- **Now:** new `lib/oma-use-ocr.py` parses `tesseract` TSV output into words, lines and
  phrases with bounding boxes and centre coordinates. `oma-use bg ocr` (alias `find-text`)
  lists matches, `oma-use bg click --ocr <text>` clicks the centre of a match, and
  `oma-use bg wait --ocr <text>` polls until the text appears. AT-SPI2 `--name`/`--ref`
  behaviour is unchanged.
- **Tests:** `test/run.sh` section 7 — TSV parser and phrase matcher unit tests plus a
  synthetic PNG end-to-end OCR run.
- **Watch on next upgrade:** new file `lib/oma-use-ocr.py` (no upstream file surgery beyond
  `# FORK PATCH: 2` markers in `bin/oma-use-bg`).

### 3. Optional headless Hyprland backend for `oma-use bg`
- **Before:** `oma-use bg start` always launched `sway` with `WLR_BACKENDS=headless`.
- **Now:** `--compositor sway|hyprland` (default `sway`) selects the backend. The Hyprland
  backend launches Hyprland inside an isolated runtime dir and private D-Bus session with a
  virtual headless output, and `--portal` optionally starts `xdg-desktop-portal` +
  `xdg-desktop-portal-hyprland` in that private session.
- **Tests:** `test/run.sh` section 8 — compositor flag parsing, backend selection and the
  generated Hyprland config/boot script.
- **Watch on next upgrade:** new file `lib/oma-use-bg-hyprland.sh` plus `# FORK PATCH: 3`
  markers in `bin/oma-use-bg`.

Drop a patch when an upstream release has it. Drop the fork when none is left.
