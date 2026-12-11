# Our patches on oma-use

Base: upstream `main` @ `6b9e6ad` (upstream had no release tag when the fork was created).
Our branch: `fork/main`. Installed version: `0.3.0+kovaforge.3`.
Check this list against the branch: `git log --no-merges upstream/main..fork/main`.

| # | Where | What was wrong | Our issue | Commits | Upstream |
|---|---|---|---|---|---|
| 1 | `install.sh` | The installer always created `~/.agents/skills/oma-use` and symlinked it into every agent-harness skill dir it found (`~/.claude`, `~/.codex`, `~/.gemini`, `~/.config/opencode`) without asking. | KovaForge installs the CLI only; a shared host must not have unrelated tools' config rewritten by a dependency installer. | `30bbb82` | Proposed upstream (opt-in skills) |
| 2 | `bin/oma-use-bg`, `lib/oma-use-ocr.py` | Targeting was AT-SPI2 only (`--name`/`--ref`). GPUI apps (ShareX Rust) expose no accessibility tree, so there was no way to find or click a visible label. | ShareX Rust UI testing on this host. | `c778357` | Proposed upstream (new feature) |
| 3 | `bin/oma-use-bg`, `lib/oma-use-bg-hyprland.sh`, `lib/oma-use-a11y.py`, `install.sh` | The hidden display was hard-wired to `sway` (`WLR_BACKENDS=headless`); on a Hyprland-only host a second compositor had to be installed and kept alive. `oma-use bg stop` also aborted on the first unit that was not loaded, leaving the compositor running. | Test ShareX Rust on the Hyprland-only Omarchy host; a clean stop must really stop. | `58672c8` | Proposed upstream (new feature) |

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

### 3. Optional headless Hyprland backend + isolated portal (`58672c8`)
- **Before:** `oma-use bg start` always launched `sway` with `WLR_BACKENDS=headless`. `oma-use bg stop` stopped the systemd units in one batch; `systemctl stop a b c` aborts the whole batch when one unit is not loaded, so a stopped display could leave `sway` and the launched apps running.
- **Now:** `oma-use bg start --compositor sway|hyprland` (default stays `sway`). The Hyprland backend boots a **second, isolated** Hyprland 0.57.2 instance:
  - own user + mount namespace (`unshare --user --map-root-user --mount --propagation private`) with `/dev/input` masked by a tmpfs, so it can never take the physical keyboard/mouse;
  - own `XDG_RUNTIME_DIR` (short, because Hyprland's IPC socket path must stay below the 108-byte `sun_path` limit), own `dbus-run-session` bus, own private config (no user keybinds/rules leak in);
  - headless output via `hyprctl output create headless OMA-1` with the requested mode and `scale = 1` (so pointer coordinates and screenshots stay 1:1), every physical output disabled;
  - `LIBSEAT_BACKEND=noop` and `AQ_NO_KMS_REQUIRED=1`; Aquamarine 0.16 has no `AQ_BACKENDS` selector, so the instance still needs the real GPU (`/dev/dri`) for its GBM allocator — masking `/dev/dri` fails with `CBackend::create() failed!`. Atomic commits on the real connectors fail with `EPERM`, i.e. the hidden display cannot change the user's screen.
  - `--portal` additionally starts `xdg-desktop-portal` + `xdg-desktop-portal-hyprland` inside that private bus. The backend is only selected when the session looks like a Hyprland session (`XDG_CURRENT_DESKTOP=Hyprland`) **and** the isolated `WAYLAND_DISPLAY` is exported — without the Wayland socket the backend aborts with `Couldn't connect to a wayland compositor`.
- **Everything else keeps working:** `shot`, `ocr`/`find-text`, `click --ocr`, `wait --ocr`, `move`, `drag`, `scroll`, `type`, `key`, `run`, `clean`, `stop`, `status`, `sessions`, `env`. Window operations are mapped to Hyprland's Lua dispatchers (`hl.dsp.focus`, `hl.dsp.window.close/float/fullscreen`); the AT-SPI2 helper learned a Hyprland window source (`--compositor hyprland`) so `tree`/`read`/`resolve` keep working.
- **Tests:** `test/run.sh` section 8 — helper syntax, installer ships the helper, `--compositor`/`--portal` validation, the generated isolated Lua config, the Hyprland window-list shape, the a11y `--compositor` flag.
- **Live-verified on this host (Hyprland 0.57.2):** ShareX Rust 22.4 Dev inside the isolated headless Hyprland — screenshot 1920x1080, OCR found `ShareX`/`Capture`/`Upload`, `click --ocr` moved the virtual pointer to the match centre (`hyprctl cursorpos` 84,111), `move`/`drag`/`scroll`/`type`/`key`/`float`/`fullscreen`/`focus`/`close`/`clean` all worked, and the isolated portal reported `portal:yes` with the Hyprland backend on the private bus.
- **Caveats:** PipeWire is not reachable inside the namespace (`pw didn't allow for a context connection`), so PipeWire-based `ScreenCast` streaming stays unavailable; the wlroots screencopy path (`zwlr_screencopy_manager_v1`) is available. The `xdg-desktop-portal-gtk` fallback backend fails (no X display) — the Hyprland backend covers Screenshot/ScreenCast/GlobalShortcuts/InputCapture. The isolated instance needs the real GPU and cannot drive DRM master.
- **Watch on next upgrade:** new file `lib/oma-use-bg-hyprland.sh` plus `# FORK PATCH: 3` markers in `bin/oma-use-bg`, `lib/oma-use-a11y.py` and `install.sh`.

Drop a patch when an upstream release has it. Drop the fork when none is left.
