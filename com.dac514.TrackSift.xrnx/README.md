# TrackSift

Years of tracker songs are full of samples you can't reach from a sample
browser. TrackSift sifts them out of your old songs, without ever changing
those songs:

- **Sift**: browse any song's samples inside Renoise, hear them, and add the
  ones you like to the song you're working on.
- **Library**: export every sample of every song as plain audio files, ready
  for [Sononym](https://www.sononym.net) or any DAW.

Formats: Renoise XRNS, Renoise 1.x RNS, FastTracker 2 XM, Impulse Tracker IT
(including compressed samples), OpenMPT MPTM, Scream Tracker 3 S3M, ProTracker
MOD and Unreal UMX music packages, also when packed with MMCMP or when their
samples use ModPlug ADPCM. The Library also exports instrument files: Renoise
XRNI and FastTracker 2 XI.

Open it from **Tools > TrackSift...** (or bind *Global > Tools > Show TrackSift*).

## Sift

1. Choose a folder of songs in the popup at the top of **Songs** (*Add folder…*).
2. Pick a song. Its samples appear in **Samples**.
3. Pick a sample. The card shows its waveform, rate, length, loop and base note.
   With *Preview on select* on, you hear it right away.
4. **Add to song** puts it in a new instrument after your last one (in a brand
   new song, into its empty first instrument), with its name, loop, base note,
   volume and panning.

Keys (the dialog must have focus):

| key | does |
|---|---|
| ↑ ↓, Page Up/Down, Home/End | move in the list |
| ← → (or Tab) | switch between Songs and Samples |
| typing | filter the list by any part of the name or folder; Backspace edits, Esc clears |
| Space | hear the sample |
| Shift+↑ / Shift+↓ | preview an octave higher / lower |
| Enter | Songs: go to its samples. Samples: add to song |

Old modules often play samples an octave or two above how they are stored.
**Preview pitch** (or Shift+↑) lets you hear them as the song did. *Add to
song* keeps the sample's own base note.

The preview plays on a temporary `[TrackSift Preview]` track (no effects, 0 dB,
centred) with a temporary `[TrackSift Preview]` instrument. Both are removed when
the dialog closes, when the song is saved, and when the tool is unloaded.
Effects on your master track still apply.

## Library (for Sononym and other DAWs)

1. **Song folders**: add the folders that hold your songs. TrackSift only reads them.
2. **Library folder**: choose an empty folder *outside* your song folders.
3. **Include**: switch formats on or off (hover a format for its full name).
   *Skip identical samples* saves a sample used in several songs or
   instruments only once. Samples count as identical when their audio is the
   same, even if Renoise saved them in different versions.
4. **Export samples**. The first run reads every song; later runs only read
   songs that changed.

The library mirrors your folders: `Library/<song folder>/<song file>/<NN instrument>.wav`
(or a folder per instrument when it has several samples). An instrument file
holds a single instrument, so its samples sit right in its folder:
`Library/<folder>/<instrument file>/<NN sample>.flac`.

- XRNS and XRNI samples are copied byte for byte (FLAC, OGG or WAV, as stored).
- Tracker samples become 16-bit WAV at the rate they play at. Each WAV carries
  its name, song and origin in its INFO tags (searchable in Sononym), and its
  root note and loop in a `smpl` chunk (read by samplers and DAWs).
- `TrackSift Index.csv` lists every sample: song, instrument, sample, file, and
  which file an identical sample was skipped in favour of.
- `TrackSift Report.txt` lists anything that could not be read.

**In Sononym**: add the library folder once as a library. After each export,
right-click the library and choose *Refresh*. Sononym does not watch folders on
its own.

## Your songs are safe

- Songs are opened read-only. TrackSift's only writer refuses any path outside
  the library folder and its own cache folder.
- A library folder inside a song folder (or the other way round) is refused.
- In the open song, TrackSift only ever adds an instrument (Add to song) and its
  temporary preview instrument and track.

## Notes

- RNS (Renoise 1.x) has no public specification. TrackSift's reader was worked
  out from real files and checked sample by sample against Renoise's own import.
  A file whose layout doesn't add up is skipped with a note in the report,
  never half-read.
- Sift doesn't show instrument files (XRNI, XI), because you can already load
  them into your song from Renoise's disk browser. The Library exports their
  samples, so you can use them in Sononym.
- A sliced XRNI keeps one sample, the whole break. Its slices are only markers
  in that sample, so the Library exports the whole break as one file.
- OpenMPT can keep an MPTM sample in a separate file instead of inside the
  song, and its FM instruments have no sample at all. TrackSift can't export
  these, so it lists them in the report.
- Temporary files for preview live in TrackSift's data folder
  (`%APPDATA%/TrackSift`, `~/Library/Application Support/TrackSift`, or
  `~/.config/TrackSift`).
