# TrackSift

A [Renoise](https://www.renoise.com) tool that sifts the samples out of old
tracker songs, without changing those songs.

- **Sift**: browse any song's samples inside Renoise, preview them (with an
  octave shift for old modules that play samples high), and add them to the song
  you're working on.
- **Library**: export every sample of every song as plain audio files with
  provenance tags, for [Sononym](https://www.sononym.net) or any DAW.

Formats: Renoise XRNS, Renoise 1.x RNS (reverse-engineered), FastTracker 2 XM,
Impulse Tracker IT (including IT214/IT215 compressed samples), OpenMPT MPTM,
Scream Tracker 3 S3M, ProTracker MOD and Unreal UMX music packages, also when
packed with MMCMP or when their samples use ModPlug ADPCM. The Library also
exports instrument files: Renoise XRNI and FastTracker 2 XI. The user guide is
the tool's own [README](com.dac514.TrackSift.xrnx/README.md).

![Sift: pick a song, pick a sample, hear it, add it](docs/images/screenshot-sift.png)

*Sift: songs on the left, the song's samples in the middle, and the chosen sample's
waveform (loop tinted), details, preview pitch and actions on the right.*

![Library: exporting every sample for Sononym or any DAW](docs/images/screenshot-library.png)

*Library: song folders in, plain audio files out, with progress while it runs.*

## How it is built

```
com.dac514.TrackSift.xrnx/
  main.lua            preferences + APP.start()
  src/app.lua         menus, keys, dialog lifecycle, background jobs on a timer
  src/ui.lua, ui/     the dialog: header, Sift view, Library view, widgets
  src/song_io.lua     preview and "Add to song" (the only code that edits the open song)
  src/renoise_io.lua  file system access for jobs; a SafeWriter for the library
  src/jobs/export.lua incremental export (pure Lua, runs in a coroutine)
  src/formats/        one reader per format + the registry in init.lua
  src/core/           pure helpers: bytes, CRC-32, inflate, zip, IT decompression, MMCMP, FLAC, WAV, PCM, paths, names
  src/model/          pure UI state: filterable list, waveform peaks, key mapping
tests/                unit tests on synthetic files (no real songs are committed)
tests/oracle.lua      dev-only: compares the readers with Renoise's own importer
```

Everything outside `app.lua`, `ui*`, `song_io.lua` and `renoise_io.lua` is plain
Lua with no `renoise.*`, so `just test` covers it under LuaJIT.

**Adding a format**: write `src/formats/<id>.lua` returning
`{ id, name, extensions, detect(head, ext), read(src, ctx) }` and add one line to
`src/formats/init.lua`. `read` returns instruments and samples with lazy
`decode()` (PCM) or `copy()` (files stored as-is). The UI's format switches, the
song lists and the export pick it up from the registry. A container (like
`src/formats/umx.lua`) gives `unwrap(src)` instead of a real `read`: it returns
the inner module as a `bytes.slice`, and the registry reads that. MMCMP packing
has no extension of its own, so `formats.read` unpacks it before choosing a
format. `instrument = true` marks an instrument file (XRNI, XI): exported, but
not listed in the Sift view, and exported without an instrument folder.

**Non-destructive by construction**: songs are opened `"rb"` only; every write
goes through `src/core/safe_write.lua`, which refuses paths outside the library
and the cache folder; the export refuses a library that overlaps a song folder.

TrackSift is built on the [ReSlop](https://github.com/dac514/reslop) starter kit.
The rest of this file is the kit's guide to the development tooling.

## Development setup

Install five things: [just](https://github.com/casey/just) (runs the chores),
[StyLua](https://github.com/JohnnyMorganz/StyLua) (formats Lua),
[lua-language-server](https://github.com/LuaLS/lua-language-server) 3.13.6 or
newer (checks Lua against the Renoise API),
[LuaJIT](https://luajit.org/download.html) (runs the unit tests), and
[Python 3.8 or newer](https://www.python.org/downloads/) (runs the script; no
packages needed).

- macOS: `brew install just stylua lua-language-server luajit`
- Windows: `winget install Casey.Just JohnnyMorganz.StyLua LuaLS.lua-language-server Python.Python.3.13`
  and `scoop install luajit` (or work inside WSL and follow the Linux line)
- Fedora, Ubuntu, WSL: `just` and `luajit` from your package manager, StyLua and
  lua-language-server from their GitHub release archives, unpacked into `~/.local/bin`

Then:

```
just doctor      # lists what is missing and where to get it
just install     # Renoise copies the tool into its Tools folder and loads it
just ping        # ok bridge at 127.0.0.1:18xxx, tool_id=com.dac514.TrackSift ...
```

No `just` yet? Every recipe is a one-liner around the script, so
`python3 scripts/renoise.py doctor` works just as well.

## Day to day

```
just check          # formatting + type check against the Renoise API
just test           # unit tests under plain LuaJIT, no Renoise needed
just reload         # full reload: zip the tool and have Renoise reinstall it (about a second)
just reload-soft    # quicker: swap in src/ without restarting the tool
just eval 'return renoise.song().transport.bpm'
just eval 'APP.show_dialog()' && just views
just log            # prints and errors from inside the tool
just screenshot     # PNG of the Renoise window and any open dialog, into dist/
just package        # dist/<Id>.xrnx, ready to share (the dev bridge is left out)
```

To publish on renoise.com, upload `dist/<Id>.xrnx` at
[renoise.com/submit/tool](https://www.renoise.com/submit/tool). The tool page
shows your tool's `README.md`, plus a `cover.png` (600x350) and a
`thumbnail.png` (120x45) from the tool folder. `docs/publishing.md` lists the
site's other rules.

## How your assistant sees Renoise

Renoise has no command line, and `print` only reaches its Scripting Terminal.
So the kit ships a small **dev bridge** inside the tool (`dev/bridge.lua`): a
TCP server on `127.0.0.1` with its own port (shown by `just ping`), living in
the tool's own Lua state. It is loaded only while `dev/` exists and never
included by `just package`. The `scripts/renoise.py` CLI talks to the bridge:

- `eval` runs Lua with full access to the tool (`APP`, `renoise`, `io`), captures
  `print` output and returns values as text.
- `views` walks the dialog tree of every registered dialog, so layout and
  state can be verified without a screenshot.
- `reload` re-zips the tool and asks Renoise to reinstall it through the OSC
  server, giving a fresh Lua state in about a second; `reload --soft` swaps in
  `src/` in place instead.
- `log` keeps the last 500 prints and errors; `check` parses the sources with
  Renoise's own LuaJIT.

Renoise's OSC server is used only as a trigger (`/renoise/evaluate` →
`renoise.app():install_tool(zip)`), because it cannot send anything back.
Screenshots are best effort per OS: on X11 every Renoise window is captured,
so an open tool dialog lands in its own PNG; elsewhere you get the whole screen
(`spectacle`, `gnome-screenshot`, `grim`, `screencapture`, PowerShell).

## Upgrading

Projects created from ReSlop don't receive later kit updates automatically.
To bring a project up to date, ask your coding assistant:

> Check the latest upgrade instructions in
> [ReSlop's UPGRADING.md](https://github.com/dac514/reslop/blob/main/UPGRADING.md)
> and apply all updates relevant to this project. Preserve project-specific
> changes and verify the result.

## Platform notes

| | Linux | macOS | Windows (native) | WSL (Linux tools, Windows Renoise) |
|---|---|---|---|---|
| Tools folder | `~/.config/Renoise/V*/Scripts/Tools` | `~/Library/Preferences/Renoise/V*/Scripts/Tools` | `%APPDATA%\Renoise\V*\Scripts\Tools` | found via `powershell.exe $env:APPDATA` |
| `just install` | OSC, else symlink | OSC, else symlink | OSC, else copy (`--link` = junction) | OSC, else copy |
| Bridge bind | 127.0.0.1 | 127.0.0.1 | 127.0.0.1 | `0.0.0.0` + token (NAT mode cannot reach the host's loopback) |
| Screenshot | window or screen | screen | screen | screen via `powershell.exe` |

WSL: `just install` writes `dev/bind` (`0.0.0.0`) and `dev/.token` so the bridge
is reachable from the WSL network namespace and still refuses unauthenticated
peers; the client tries `127.0.0.1`, the default gateway and the resolv.conf
nameserver as hosts. With mirrored networking (`.wslconfig`), pass
`--loopback` to keep everything on localhost. Paths handed to Renoise are
converted with `wslpath -w`.

Environment overrides: `RENOISE_PREFS_DIR`, `RENOISE_VERSION`, `RENOISE_HOST`,
`RENOISE_DEV_PORT`, `RENOISE_OSC_PORT`.

## Credits and license

MIT. Bundles the MIT-licensed
[renoise/definitions](https://github.com/renoise/definitions) and guide pages from
[renoise/xrnx](https://github.com/renoise/xrnx); see the `UPSTREAM.md` files for
the exact commits.
