<p align="center">
  <img src="icon.png" width="180" alt="TextShot icon">
</p>

<h1 align="center">TextShot</h1>

<p align="center">
  Drag a region of the screen and the <b>recognised text lands on the clipboard</b>.<br>
  Tuned for documents that mix Korean and English, and for code screenshots.
</p>

```
⌘⇧1        drag a region → text copied
⌥⌘⇧1       drag a region → text pasted into the frontmost app
```

Press `Space` while dragging to capture a window; `Esc` cancels.

---

## Why other OCR workflows mangle Hangul

Most macOS OCR tools — Alfred's Multi OCR included — call Vision but miss two
things, and Korean comes out as nonsense:

1. **`recognitionLanguages` is never set.** Vision defaults to `["en_US"]`, so
   Korean is force-decoded as English.
   (Alfred's source: `~/Library/Application Support/Alfred/Automation/Tasks/`
   `com.alfredapp.automation.core/image-manipulation/.common/Resources/ocr.swift`)
2. **`ko-KR` exists only at `.accurate` level.** `.fast` supports six Latin
   languages (`en-US, fr-FR, it-IT, de-DE, es-ES, pt-BR`) and cannot read
   Hangul at all.

Measured on one image:

| Configuration | Result |
|---|---|
| Alfred default (accurate, no languages) | Korean lines dropped entirely, or `recognition bandages` |
| Alfred `Fast` | `oFa OCR E4IAE` — total garbage |
| **TextShot** | `한글 OCR 정확도 테스트` — correct |

## How the settings were chosen

By measurement against ground truth (Levenshtein distance), not by guessing.

| Setting | Choice | Reason |
|---|---|---|
| `recognitionLevel` | `.accurate` | `ko-KR` exists only here |
| `automaticallyDetectsLanguage` | `true` | Beat an explicit list on every sample (mixed doc 100% vs 98.4%) |
| `recognitionLanguages` | `ko-KR, en-US` | Still applied as candidate hints when auto-detect is on |
| `usesLanguageCorrection` | `false` | Won on code, tied on Korean prose — keeps identifiers intact |
| Upscaling | only for tiny glyphs | Helps below 20px (97.3% → 100%), hurts on Retina |
| Contrast / inversion | off by default | Under 1.5% either way; a contrast boost is destructive (97% → 70%) |

Measured accuracy: Korean prose **99–100%**, mixed Korean+code **100%**,
dark-mode IDE screenshots **97–98%**.

## What Vision does not give you

Vision returns bare per-line text and throws away indentation, blank lines and
reading order. TextShot rebuilds them from the geometry.

- **Reading order** — observations sorted vertically then horizontally, with
  fragments on a shared baseline merged into one line
- **Blank lines** — a vertical gap wider than the line pitch becomes a break
- **Code indentation** — recovered from x-offsets and the measured glyph width
- **Punctuation repair** — the table below, applied *only to lines that read as
  code*

| Misread | Repaired to | Guard |
|---|---|---|
| `'클릭 ${n}회'` | `` `클릭 ${n}회` `` | a single-quoted string containing `${` is meaningless in JS |
| `luserId]` | `[userId]` | only when the brackets are already unbalanced |
| `$fuserId}` | `${userId}` | only when the braces are already unbalanced |
| `—-frozen-lockfile` | `--frozen-lockfile` | only token-initial, immediately before a word |
| `1/ 캐시 미스` | `// 캐시 미스` | only when the capture contains 2+ code lines |
| `}, [count]) ;` | `}, [count]);` | trailing space before the semicolon |
| `" " ' ' » ‹ …` | `" ' >> < ...` | typographic quotes on code lines |

None of this touches Korean prose: on a code line an em dash is almost always a
misread `--`, but in a Korean comment it is legitimate punctuation.

---

## Install

```bash
./build.sh
```

Builds a universal binary, signs it, and installs `/Applications/TextShot.app`
(`~/Applications` if `/Applications` is not writable; override with
`TEXTSHOT_INSTALL_DIR`). Command Line Tools are enough. The only download is the
[Sparkle](https://sparkle-project.org) 2.9.5 updater, checked against a pinned
SHA-256; offline, the build still succeeds without the updater. Signing uses the
keychain identity `TechJuice Local Code Signing` (or `CODESIGN_IDENTITY`) when
it exists, ad-hoc otherwise.

Hotkeys ship as a Karabiner-Elements rule:

```sh
mkdir -p ~/.config/karabiner/assets/complex_modifications
cp karabiner/textshot.json ~/.config/karabiner/assets/complex_modifications/
```

Then enable "TextShot" under Karabiner-Elements → Complex Modifications → Add
predefined rule. The default is <kbd>⌘⇧1</kbd>, next door to the system
⌘⇧3/4/5 screenshot family.

### Permissions

First run asks for **Screen Recording** (System Settings → Privacy & Security →
Screen & System Audio Recording). `⌥⌘⇧1` also needs **Accessibility**.

Ad-hoc re-signing changes the code hash and silently invalidates existing TCC
grants, so `build.sh` resets them — but only when the signing requirement
actually changed (with ad-hoc, any code change; with a stable identity, the
grants survive rebuilds).

---

## Command line

```
textshot [options]

  --window        pick a window instead of dragging a region
  --screen        capture the whole screen
  --file <path>   OCR an image file
  --clipboard     OCR the image already on the clipboard
  --lang a,b      language hints (default ko-KR,en-US)
  --correct       enable language correction (off by default: keeps identifiers)
  --raw           Vision's raw lines, no layout or code repair
  --no-indent     do not rebuild code indentation
  --invert        invert before OCR (rarely needed; try on dark captures)
  --mono          desaturate before OCR (rarely needed; try on colourful terminals)
  --paste         also press ⌘V into the frontmost app
  --print         write to stdout (implies --no-hud)
  --hud/--no-hud  force the on-screen confirmation on or off
  --keep <dir>    keep the captured PNG
  --self-test     print diagnostics
  --check-updates check for a new version now
```

TextShot updates itself through [Sparkle](https://sparkle-project.org). There is
no menu bar item to hang a "Check for Updates…" command on, so the check runs in
the background once a day — while a capture's confirmation HUD is on screen —
or on demand with `--check-updates`. The feed is this repository's
`appcast.xml`; a found update is downloaded in the background and installed
silently after TextShot exits, without relaunching it.

To use it from a shell:

```bash
ln -sf "/Applications/TextShot.app/Contents/MacOS/TextShot" ~/.local/bin/textshot
```

> Invoking the binary directly makes the *terminal* the owner of the Screen
> Recording grant. `--file` and `--clipboard` need no permission, so they are
> unaffected.

Change the default languages without rebuilding:

```bash
defaults write com.techjuicelab.textshot languages -array ko-KR en-US ja-JP
```

---

## Wiring it to other launchers

**Alfred** — attach a Hotkey trigger or Keyword input to a Run Script action:

```bash
open -gna TextShot
```

**Shortcuts** — a "Run Shell Script" action with the same command, then assign a
keyboard shortcut to the shortcut.

Prefer `open -gn` in both cases. Calling the binary directly attaches the Screen
Recording grant to the launcher instead of to TextShot.

---

## Limits

Vision-level limits that post-processing cannot fix:

- **Letter case** — small text yields `usestate` for `useState`, `macos` for `macOS`
- **Symbol glyphs** — `▲ ✓ ⚠` come back as `•` or worse
- **`JSON.parse` → `JSON-parse`** — period/hyphen confusion, deliberately not
  repaired because it would corrupt legitimate kebab-case code
- **Single hyphens** — `--filter` read as `-filter`. Real single-dash long flags
  exist (`find -name`), so this cannot be auto-corrected. `--mono` sometimes helps
- No PDF support. For page-wise PDF OCR, Alfred's Multi OCR is the better tool

Runs are logged to `/tmp/textshot.log`.

## Uninstall

```sh
rm -rf /Applications/TextShot.app ~/Applications/TextShot.app
rm -f  ~/.config/karabiner/assets/complex_modifications/textshot.json
defaults delete com.techjuicelab.textshot 2>/dev/null
```

Then disable the "TextShot" rule in Karabiner-Elements (or whichever launcher
you wired it to).

## License

[MIT](LICENSE) © TechJuiceLab
