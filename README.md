# Multi-Disc Plugin for Lyrion Music Server

Multi-Disc plugin for Lyrion Music Server (and Logitech Media Server 7.9+).

This plugin is designed to automatically detect CD or disc numbers (and disc subtitles) in album names during scanning. When found, this content is removed from the album name and the tags are updated in the server database so Lyrion can group the discs together into a single multi-disc set.

> **Note:** A separate setting in Lyrion (**Settings -> My Music -> Group multi-disc albums**, enabled by default) controls whether multi-disc sets are displayed as a single album or as separate discs. In either case, having MultiDisc normalize the tags makes browsing multi-disc sets much cleaner.
> Suggestion: changing the default display of track titles (**Settings -> Interface -> Title Format** to "DISC-TRACKNUM. (DISCSUBTITLE) TITLE") will make browsing box set playlists clearer.

## Recognition Rules and Limitations

By default, the words `"cd"` or `"disc"` (case-insensitive) are recognized in an album name, and disc numbers must be integers from 1 to 99. The disc keyword regular expression (`CD|disc` by default) can be customized in the plugin settings (for example, to add international terms such as `disque` or `disco`). Leading zeros are ignored. Parentheses `()`, square brackets `[]`, and curly braces `{}` surrounding the disc number or subtitle are cleaned up automatically, including minor mismatched or unclosed bracket typos.

Letters and Roman numerals are not recognized as disc numbers by default. Examples that are not handled automatically include: `"CD A"`, `"Disc II"`, `"#1"`, `"IV"`, `"LP 1"`, `"Vol 1"`, `"Set 1"`, and `"Side A"`. While some of these could be matched via custom regular expressions, they carry a much higher risk of false positives in a large library (for example, `"Symphony #5"` or `"Greatest Hits Vol. 1"`). For those releases, you can tag the files directly or use the `SETNAME` override described below.

Examples of album names handled by MultiDisc:
- `"Still Live - cd 1"`
- `"Alone Together: The Best of The Mercury Years (Disc 1 of 2)"`
- `"Unearthed - Disc 1: Original songs"`
- `"Synchronicity (CD 1/6) Live (part 1)"`

## How Tags Are Updated

- **DISC:** Set to the detected disc number if `DISC` is not already present.
- **DISCC:** Set to the optional total disc count (e.g., `"cd 1 of 6"` or `"CD 1/6"`) if `DISCC` is not already present.
- **DISCSUBTITLE:** Any text to the right of the disc/CD number is extracted and stored as `DISCSUBTITLE` (unless `DISCSUBTITLE` is already set).
- **ALBUM:** The matched disc token, subtitle, and any dangling punctuation or brackets are removed so all discs in the set share an identical album title. An optional suffix (default: `" - boxset"`) is appended to flag the album as a multi-disc set.
- **COMMENT:** Whenever the album name is modified, the label `ORIGINAL_ALBUM` (configurable in settings) followed by the original album name is appended to the track's `COMMENT` tag in the database.

## Safety Checks, Overrides, and Skipped Albums

- **Ignore flag (`NOMULTIDISC`):** If `NOMULTIDISC` (configurable in plugin settings) appears in a track's `COMMENT` tag, MultiDisc leaves the track completely untouched. Use this to prevent false positives on titles that happen to contain `"CD"` or `"Disc"` followed by a number.
- **Missing album title:** There must be text to the left of the disc number in the album name. If removing the disc marker would leave an empty album name (such as `"cd2"` or `"cd2: (subtitle)"`), processing is aborted so the album is not given an empty name.
- **Pre-existing disc tags:** Albums that already have `DISC` or `DISCC` tags set are still processed so redundant disc text in the album name can be cleaned up, without overwriting your existing disc numbers. However, if the disc number in the album name disagrees with an existing `DISC` tag, processing is aborted without making any changes.
- **Manual override via `SETNAME`:** For multi-disc sets with naming schemes that defeat automatic detection (such as `"At The Blue Note, The Complete Recordings IV"`, `"Live at the Blackhawk #1"`, or `"Disc 1: Today!"`), add `SETNAME` followed by the desired title to the track's `COMMENT` tag (use quotes for multi-word titles, e.g., `SETNAME "At The Blue Note"`).
- **Non-destructive:** This plugin never modifies your actual audio files on disk—only the metadata stored in Lyrion's database.

## Configuration

Plugin settings can be configured in the Lyrion web UI under **Settings -> Plugins -> Multi-Disc**.

Replaces an earlier abandoned patch here: [LMS-Community/slimserver PR #18](https://github.com/Logitech/slimserver/pull/18 "Logitech slimserver pull 18")
