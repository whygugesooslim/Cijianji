<div align="center">

[中文](README.md) · English

# Cijianji (此间集)

**Of all the vastness of heaven and earth, I claim this small corner. Never intending a book, the days gather into a volume.**

A local-first, account-free personal journal built natively for **iPhone, iPad, and Mac**.<br>
Keep words, photos, voice recordings, and sketches inside six living procedural landscapes—synced through an end-to-end encrypted folder and preserved forever in an open `.diary` archive format.

<p>
  <a href="https://github.com/whygugesooslim/Cijianji/releases/latest"><img src="https://img.shields.io/badge/iPhone%20Stable-v1.14.7-9A723A?style=flat-square" alt="iPhone Stable v1.14.7"></a>
  <a href="https://github.com/whygugesooslim/Cijianji/tree/preview/three-platforms"><img src="https://img.shields.io/badge/3--Platform%20Preview-v1.15.0_(49)-5C6F82?style=flat-square" alt="iPhone · iPad · Mac Preview v1.15.0 (49)"></a>
  <img src="https://img.shields.io/badge/Platforms-iOS%2026+%20%7C%20iPadOS%2026+%20%7C%20macOS%2026+-2E465E?style=flat-square" alt="iOS 26+ | iPadOS 26+ | macOS 26+">
  <img src="https://img.shields.io/badge/Stack-Swift%206%20%C2%B7%20Metal%20%C2%B7%20SQLCipher-4A6075?style=flat-square" alt="Swift 6 · Metal · SQLCipher">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Non--Commercial%201.0-6B7B8C?style=flat-square" alt="Cijianji Non-Commercial License 1.0"></a>
</p>

[Quick Start](#quick-start) · [Three Platforms](#three-platforms) · [Six Worlds & Gestures](#six-worlds--gestures) · [Writing & Sealing](#writing-time--sealing) · [Search & On This Day](#on-this-day--combined-search) · [Privacy & Sync](#privacy-sync--backup) · [Build from Source](#build-from-source) · [Developer's Note](#developers-note)

</div>

![Overview of Cijianji 1.15.0: Daybreak Nebula home screen, theme arc, light dust, writing, photos & voice, month view, year view, and all six themes](Screenshots/overview.webp)

---

## Quick Start

> GitHub currently distributes source code only (no prebuilt `.ipa` or `.dmg` binaries yet). Build on a Mac with **Xcode 26.3+**—no account required.

| Release | Supported Devices | Direct Links | How to Run in Xcode |
| --- | --- | --- | --- |
| **iPhone Stable (1.14.7)** `This branch` | iPhone (iOS 26+) | [Release Notes](https://github.com/whygugesooslim/Cijianji/releases/latest) · [Source ZIP](https://github.com/whygugesooslim/Cijianji/archive/refs/tags/v1.14.7.zip) · [Build Guide](#build-from-source) | Select scheme `Diary` → iPhone → `⌘R` |
| **Three-Platform Preview (1.15.0)** | **iPhone · iPad · Mac** (26+) | [Preview Branch](https://github.com/whygugesooslim/Cijianji/tree/preview/three-platforms) · [Release Notes](https://github.com/whygugesooslim/Cijianji/releases/tag/v1.15.0-preview.2) · [Source ZIP](https://github.com/whygugesooslim/Cijianji/archive/refs/tags/v1.15.0-preview.2.zip) | `Diary` for iPhone/iPad; **`DiaryMac` for Mac** → `⌘R` |

---

## Three Platforms

iPhone, iPad, and Mac share the same *Daybreak Nebula* sky, the same journal data model, and the same end-to-end encrypted folder format—while each platform is crafted for its own posture and input ergonomics. **Every window keeps its own reading position, and only one window writes to a local library at a time so multi-window sessions never overwrite drafts.**

| Platform | Focus | Signature Interactions |
| --- | --- | --- |
| **iPhone** | Capture anywhere, drift back anytime | Spread two fingers to write, pinch for Month/Year; hold empty space to summon light dust, glide slowly to illuminate a star, lift to read; fluid page-turn swiping |
| **iPad** | Landscape spread & effortless ink | Spacious single-page landscape editor; tap the pin button to anchor a past day on the left while writing today on the right; PencilKit drawing; automatic date-flip toggle in narrow split windows |
| **Mac** | Wide-window skimming & keyboard speed | Hover a star and hold **Space** to peek (release to return to the sky); `⌘F` dual-pane search with live right-hand preview; **Shift-click** any star to compare two days side by side |

<p align="center">
  <a href="Screenshots/ipad-spread.webp"><img src="Screenshots/ipad-spread.webp" width="49%" alt="iPad landscape spread: pinned reference entry on the left, live writing for today on the right"></a>
  <a href="Screenshots/mac-search.webp"><img src="Screenshots/mac-search.webp" width="49%" alt="Mac wide-window dual-pane search with highlighted snippet list on the left and live preview on the right"></a>
  <br>
  <sub>iPad landscape spread (pinned reference + writing) · Mac dual-pane search & live preview</sub>
</p>

<p align="center">
  <a href="Screenshots/mac-spread.webp"><img src="Screenshots/mac-spread.webp" width="49%" alt="Mac side-by-side comparison of two entries over translucent Daybreak Nebula"></a>
  <a href="Screenshots/ipad-writing.webp"><img src="Screenshots/ipad-writing.webp" width="49%" alt="iPad landscape single-page distraction-free writing"></a>
  <br>
  <sub>Mac Shift-click side-by-side reading · iPad single-page landscape writing</sub>
</p>

<details>
<summary>Mac keyboard shortcuts</summary>

| Shortcut | Action |
| --- | --- |
| `⌘N` / `⌘↩` | Write now / Finish editing |
| `⌘⇧N` | Open a new independent window |
| `⌘F` | Dual-pane search (`↑` / `↓` to preview matches, `↩` to open full entry) |
| `⌘Y` | Time overview (Month / Year) |
| `←` / `→` | Earlier / later entry (skips empty days) |
| Hold `Space` | Peek the hovered star; release to return, or press `↩` to stay |
| `Shift` + click / `⌘⇧P` | Pin an entry as a side-by-side reference |
| `⌘⇧I` | Insert photos while editing |
| `⌘⇧L` | Lock immediately (when App Lock is enabled) |
| `Esc` | Step back (reader → search → sky) |

</details>

---

## Six Worlds & Gestures

The home screen has no persistent buttons or toolbars—left undisturbed, it breathes like a living wallpaper. Days you have written about rest as quiet points of light inside clouds, starfields, and water.

- **Light Dust**: Press and hold empty space on *Daybreak Nebula* or any night sky to watch luminous pearl-white and soft-gold dust streams rise from every edge and converge into your recorded stars. Slide slowly toward a glow to illuminate it, lift to read, or move away to cancel.
- **Spread to Write**: Spread two fingers on the home screen to start writing immediately with debounced autosave; tap **Done** to read or the top-right quill to continue.
- **Fluid Page Turning**: Swipe left for earlier days and right for later days, automatically skipping blank dates. Date, body, and stamps follow your finger while the sky stays anchored; pause or reverse at any moment.
- **Pinch to Zoom Out**: Pinch once for the **Month** overview (tap any date orb to read directly; close to return to that month) and pinch again for the **Year** overview with calligraphic Kai numerals.
- **Tap Empty Space**: Reveal **Themes**, **Search**, **Random Memory**, and **On This Day**. Long-press **Themes** to jump straight to Settings, or long-press the app icon on the Home Screen for quick actions.

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="Daybreak Nebula home screen with airy pearl-white, gold, and silver-blue clouds and delicate starlight"></a>
  <a href="Screenshots/light-dust.webp"><img src="Screenshots/light-dust.webp" width="32%" alt="Luminous white-gold dust streams converging on Daybreak Nebula"></a>
  <a href="Screenshots/night-dust.webp"><img src="Screenshots/night-dust.webp" width="32%" alt="Silver-gold dust arcs sweeping across Silent Milky Way"></a>
  <br>
  <sub>Daybreak Nebula · Daylight light dust · Silent Milky Way light dust</sub>
</p>

<details>
<summary>Interactive demos & Month / Year overviews</summary>

<p align="center">
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp" width="32%" alt="Swiping along the arc to preview all six themes"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp" width="32%" alt="Spreading two fingers to launch the writing sheet"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp" width="32%" alt="Pinching continuously from home to month and year views"></a>
  <br>
  <sub>Arc theme picker · Spread to write · Continuous pinch zoom (early demo captures)</sub>
</p>

<p align="center">
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="36%" alt="Month overview with glowing date orbs"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="36%" alt="Year overview with Kai month clusters"></a>
  <br>
  <sub>Month view (tap date to read) · Year view (Kai months)</sub>
</p>

</details>

---

## Writing, Time & Sealing

Multiple notes written on the same day flow chronologically, each closing with a quiet stamp showing the **actual local time** and an optional **city or place name** (preserved unchanged across time zones).

- **Before 5:00 AM Still Belongs to Yesterday**: Writing between `00:00` and `04:59` defaults to yesterday's page (unless yesterday is already sealed), while the passage stamp honestly records the current local date and time. Tap the header date while editing to switch between today and yesterday or delete an unsealed day; tap a stamp to move a single passage between unsealed days without altering its original timestamp.
- **No Regrets (Automatic Sealing)**: Today and yesterday stay editable; older entries seal automatically into read-only pages. Press and hold **Done** until the gold ring completes to seal an entry early. Any post-seal additions or cross-device sealed conflicts are kept in a dedicated comparison tab in the upper right.
- **Text, Photos, Voice & Sketches**: Tap `+` to weave in—or leave standalone—media stored as independent originals (safe even if deleted from Photos).
  - **Typography & Rich Spans**: Tap `Aa` for headings, subheadings, ink tones, font sizes, and inline styles (stored as compact UTF-16 spans). Short text-only entries naturally scale up with generous whitespace on reading.
  - **Automatic Photo Tiling & Hi-Res Zoom**: Adjacent uncaptioned photos in the same passage tile automatically while preserving order and aspect ratios. Long-press to add captions, reorder, split, or merge groups; full-screen viewing decodes 48 MP tiles on demand while retaining EXIF and wide-gamut detail.
  - **Streaming Encrypted Audio**: Drag horizontally along the waveform to seek or vertically to scroll; pauses automatically on calls or headphone disconnect. Long recordings stream-decrypt in chunks without writing plaintext files to disk, with crash-safe recovery if saving is interrupted.
  - **Transparent Sketches**: Dedicated drawing canvas with colors, stroke widths, eraser, undo, and captions; reading hides the frame and lets strokes breathe over the sky.

<p align="center">
  <a href="Screenshots/writing.webp"><img src="Screenshots/writing.webp" width="32%" alt="Clean writing page over Daybreak Nebula with liquid-glass controls"></a>
  <a href="Screenshots/reading.webp"><img src="Screenshots/reading.webp" width="32%" alt="Distraction-free reading layout"></a>
  <a href="Screenshots/photos-audio.webp"><img src="Screenshots/photos-audio.webp" width="32%" alt="Tiled lakeside photos with caption, city stamp, and audio waveform"></a>
  <br>
  <sub>Writing · Reading · Photo tiling, captions & voice</sub>
</p>

<details>
<summary>Short-note, voice-note & long-form typography examples</summary>

<p align="center">
  <a href="Screenshots/short-note.webp"><img src="Screenshots/short-note.webp" width="32%" alt="Short single-sentence note with enlarged type and airy whitespace"></a>
  <a href="Screenshots/voice-note.webp"><img src="Screenshots/voice-note.webp" width="32%" alt="Inline voice waveform between paragraphs"></a>
  <a href="Screenshots/long-note.webp"><img src="Screenshots/long-note.webp" width="32%" alt="Long-form entry with title hierarchy"></a>
  <br>
  <sub>Adaptive short note · Text & voice · Long-form entry</sub>
</p>

</details>

---

## On This Day & Combined Search

Two paths back to your memories—serendipity and precision:

- **On This Day**: Whenever previous years contain entries for today's date, tapping empty space reveals an **On This Day** prompt starting with the most recent year. Swipe across years or jump from the footer; once read for the day it tucks away from the home screen while remaining available in an empty search sheet.
- **Combined Search**: Searches body text, photo/sketch captions, cities, places, and post-seal additions in milliseconds, combinable with **year / custom date ranges** and **All / Photos / Audio / Sketches** filters. Leaving the query blank and choosing **Photos** or **Sketches** lists captions directly without decoding full images.

<p align="center">
  <a href="Screenshots/search-on-this-day.webp"><img src="Screenshots/search-on-this-day.webp" width="32%" alt="iPhone search sheet with media filter glass slider and On This Day years"></a>
  <a href="Screenshots/mac-search.webp"><img src="Screenshots/mac-search.webp" width="64%" alt="Mac dual-pane search and live highlighted preview"></a>
  <br>
  <sub>iPhone search sheet & On This Day · Mac dual-pane search & live preview</sub>
</p>

| Query | Matching Behavior |
| --- | --- |
| `杭州 雨` | Space-separated terms that must all appear on the **same day** (across passages, captions, and stamps) |
| `杭州 雨 -西湖` | Matches above while excluding any day mentioning `西湖` |
| `下雨` | Exact phrase matches first, followed by ordered Chinese character matches separated by up to 3 characters |
| `“下雨”` | Straight or curly quotes enforce exact contiguous phrase matching |
| `！？` / `雨 -😊` | Exact punctuation sequences and emoji inclusion/exclusion |
| `二〇二六 café` | Supports `〇`, extended CJK ideographs, and case/diacritic folding (`Cafe`, `CAFÉ`) |

---

## Themes & Typography

Three daylight landscapes (**Daybreak Nebula**, **River of Dreams**, **Clouds at Dawn & Dusk**) and three night skies (**Starlight**, **Silent Milky Way**, **Fleeting Fragments**) rest along a translucent bottom arc—procedurally rendered with C and Metal so backgrounds never repeat in short loops and new entries never shift older stars.

- **River of Dreams**: Tap the water or title a second time to cross-fade between **Ripples** and **Glass** finishes.
- **Clouds at Dawn & Dusk**: The color warmth of cloud openings adapts to the actual local time of that day's first entry.
- **Automatic Switching & Fonts**: Supports **Follow System Theme** (remembering separate manual light/dark choices) and **Shuffle on Switch**; bundled licensed fonts let you preview and switch between **Handwritten Kai** (default), Classic, Song, and Thin PingFang.

<p align="center">
  <a href="Screenshots/theme-arc.webp"><img src="Screenshots/theme-arc.webp" width="32%" alt="First-launch bottom arc theme selector with Daybreak Nebula centered"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp" width="32%" alt="River of Dreams cross-fading between ripples and glass facets"></a>
  <a href="Screenshots/theme-fragments.webp"><img src="Screenshots/theme-fragments.webp" width="32%" alt="Theme picker with Fleeting Fragments selected"></a>
  <br>
  <sub>Daybreak Nebula arc picker · River of Dreams (Ripples / Glass) · Fleeting Fragments</sub>
</p>

<details>
<summary>All six home screen landscapes</summary>

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="Daybreak Nebula"></a>
  <a href="Screenshots/clouds.webp"><img src="Screenshots/clouds.webp" width="32%" alt="Clouds at Dawn & Dusk"></a>
  <a href="Screenshots/river.webp"><img src="Screenshots/river.webp" width="32%" alt="River of Dreams"></a>
  <br>
  <sub>Daybreak Nebula · Clouds at Dawn & Dusk · River of Dreams</sub>
</p>

<p align="center">
  <a href="Screenshots/starlight.webp"><img src="Screenshots/starlight.webp" width="32%" alt="Starlight"></a>
  <a href="Screenshots/milky-way.webp"><img src="Screenshots/milky-way.webp" width="32%" alt="Silent Milky Way"></a>
  <a href="Screenshots/fragments.webp"><img src="Screenshots/fragments.webp" width="32%" alt="Fleeting Fragments"></a>
  <br>
  <sub>Starlight · Silent Milky Way · Fleeting Fragments</sub>
</p>

</details>

---

## Privacy, Sync & Backup

Cijianji has **no accounts and no proprietary cloud servers**. Your journal lives exclusively on your device, inside the encrypted folder you explicitly authorize, and in the `.diary` backups you export yourself.

| Layer | Storage / Transport | Encryption & Credentials | Highlights |
| --- | --- | --- | --- |
| **App Lock** | Local SQLCipher DB + 1 MiB chunk-authenticated AES-GCM media | Passcode / Face ID / Dual-factor + **App Lock Recovery Key** | Hides all past entries while allowing **locked isolated writing** that merges upon next unlock |
| **Folder Sync** | Dedicated empty folder you choose (e.g., iCloud Drive) | Client-side encrypted batches + **Dedicated Sync Recovery Key** | Never uploads local DB or keys; merges offline edits & **1.15.0 Conflict Review** protects concurrent edits/deletes |
| **Encrypted Backup** | Single `.diary` authenticated archive | Shares the **App Lock Recovery Key** (32 hex chars) | Full-stream EOF verification, non-destructive missing-day restore, and single-asset integrity repair |
| **Offline Unpack & Export** | In-app plaintext/PDF export + open desktop CLI | Open [binary spec](Tools/FORMAT.md) + [`unpack_diary.py`](Tools/unpack_diary.py) | Unpack to daily Markdown, original media, and JSON with only Python—no app, Apple ID, or internet required |

> **Important**: The **App Lock / Backup Recovery Key** (8 groups × 4 chars) and the **Folder Sync Recovery Key** (8 groups × 8 chars) are completely independent and **shown only once upon creation**. Store both safely apart from your backups.

<p align="center">
  <a href="Screenshots/theme-settings.webp"><img src="Screenshots/theme-settings.webp" width="32%" alt="Gear icon in the theme picker opens Settings"></a>
  <a href="Screenshots/settings.webp"><img src="Screenshots/settings.webp" width="32%" alt="1.15.0 Settings showing App Lock, body font, Folder Sync, encrypted backup, export, and local storage"></a>
  <a href="Screenshots/app-lock.webp"><img src="Screenshots/app-lock.webp" width="32%" alt="App Lock configuration with passcode, Face ID, dual-factor, and auto-lock timer"></a>
  <br>
  <sub>Settings entry · 1.15.0 Settings overview · App Lock options</sub>
</p>

<details>
<summary>App Lock details: unlock modes, locked writing & emergency reset</summary>

- **Unlock & Lock Timing**: Supports 6-digit, custom numeric (6+ digits), or mixed passcodes (8+ chars), with Face ID quick unlock or Face ID + passcode dual verification. Masks immediately on backgrounding and locks after your chosen timeout (Immediate / 1 min default / 5 min / 15 min / Custom / Relaunch only), with monotonic-clock exponential backoff surviving restarts.
- **Viewing History Protection**: Dates lit up on the river and the last-viewed date of **On This Day** encrypt alongside your library and clear from memory on lock.
- **Writing While Locked**: When locked, past entries disappear behind a pristine sky, yet anyone holding the unlocked device can spread two fingers (or use a Home Screen shortcut) to jot down a new entry. New writing encrypts with an isolated ephemeral key, lets you review only the current session, and automatically merges into the proper day upon next unlock (saving alongside if sealed).
- **Emergency Access & Reset**: After re-enrolling Face ID, unlock once with your journal passcode to re-authorize biometrics. If biometrics fail or you forget your passcode, system device authentication paired with your full recovery key grants access or resets the passcode without silently rotating the recovery key.

</details>

<details>
<summary>Folder Sync details: setup, conflict review & folder tidying</summary>

Open **Settings → Folder Sync** on iPhone/iPad (or **Cijian → Data & Sync…** on Mac) and select the same **dedicated empty folder** in iCloud Drive (or another Files provider):

1. On your first device, create and select an empty folder, record and confirm the **Sync Recovery Key (8 groups × 8 characters)**, and enable sync.
2. Once the folder appears on another device, select the same folder there and enter the same Sync Recovery Key.

**Merge & Fault-Tolerance Behavior**

- Each device maintains its own local SQLCipher database and search index; only immutable client-side encrypted batches and media blobs touch the shared folder, without relying on wall clocks or file modification times.
- Independent passages written on different devices for the same day order chronologically by actual start time; post-seal edits appear in a comparison tab.
- **1.15.0 Conflict Review**: If an unsealed passage is edited differently on two offline devices—or edited on one while deleted on another—Cijianji holds that day's merge, preserves both texts and attachments, and keeps syncing all other days. Open **Conflict Review (`核对异稿`)** to inspect by date and choose **Keep All Versions**. *(1.14.8 and earlier share a compatible folder format without this unsealed-passage safeguard; avoid concurrent edits/deletes on the same passage until every device runs 1.15.0.)*
- Missing assets or a damaged batch only defer that specific day; turning sync off preserves both local and folder copies, and saved device keys can be forgotten selectively or completely.
- **Tidy Sync Folder**: Verify and prune superseded batches (plus recognizable temp files older than 30 days), and optionally archive encrypted attachments unreferenced for 30+ days to a separate empty folder after read-back verification.

</details>

<details>
<summary>Encrypted backups, exports & desktop offline unpacker</summary>

- **`.diary` Encrypted Backup (Settings → Encrypted Backup & Restore)**:
  - **Export**: Packs every entry and original asset into a single authenticated archive using 600,000-round PBKDF2-HMAC-SHA256 and 1 MiB AES-256-GCM chunks.
  - **Verify**: Authenticates every chunk through the `finished` trailer and reports day and deduplicated asset counts without touching your local library.
  - **Restore & Repair**: Adds only missing days while keeping local entries intact (reporting any seal-time or deletion-history differences). Under **Local Storage → Check Integrity**, missing originals can be repaired individually from a verified backup.
- **Plaintext & Journal PDF Exports**: Export a single entry, custom selection, date range, or full library as **Journal PDF** (audio rendered as waveforms + duration), **Text & Original Media** (playable audio + original EXIF photos), or **Plain Text**. Reads one day at a time in the background, cancels cleanly mid-layout, and discards stale output if you edit during export.

**Unpack Offline on Any Computer (No App, Apple ID, or Internet Needed)**

With Python 3.9+, run inside `Tools/` (use `py` instead of `python3` on Windows):

```sh
python3 -m pip install cryptography
python3 unpack_diary.py journal.diary --verify
python3 unpack_diary.py journal.diary --output my-journal --json
```

Enter your recovery key at the hidden prompt to verify or unpack into daily `YYYY-MM-DD.md` files (preserving headings, inline styles, embedded photos/sketches, captions, and `media/` audio links) plus an optional structured `journal.json`. See [Tools/FORMAT.md](Tools/FORMAT.md) for the full binary specification.

</details>

---

## Build from Source

> **Preview note**: Use an isolated bundle identifier, sample entries, and a fresh dedicated sync folder while testing. Real-device Apple Pencil testing, personal-team Mac signing, and long-running three-device iCloud Drive verification are still in progress.

### Requirements & Clone

- **Toolchain**: Mac with **Xcode 26.3+** (Swift 6)
- **Targets**: iOS 26+ / iPadOS 26+ / macOS 26+

```sh
# 1) Clone iPhone Stable (1.14.7 · main branch)
git clone https://github.com/whygugesooslim/Cijianji.git

# 2) Clone iPhone / iPad / Mac Preview (1.15.0)
git clone --branch preview/three-platforms --single-branch https://github.com/whygugesooslim/Cijianji.git

cd Cijianji && open Diary.xcodeproj
```

Choose a scheme and destination, then press `⌘R`. The first build fetches [SQLCipher.swift 4.22.0](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0) and runs [Tools/Scenery/bake.sh](Tools/Scenery/bake.sh) (Metal) or [Tools/mac_icon.py](https://github.com/whygugesooslim/Cijianji/blob/preview/three-platforms/Tools/mac_icon.py) automatically.

| Platform | Xcode Scheme | Destination |
| --- | --- | --- |
| **iPhone** | `Diary` | iPhone Simulator or signed iPhone |
| **iPad** | `Diary` | iPad Simulator or signed iPad |
| **Mac** | `DiaryMac` | My Mac |

### Device Signing Setup

Simulators run directly with zero configuration. For physical devices or Keychain-enabled Mac builds:

1. Sign in to your Apple account in Xcode.
2. Copy [Config/Local.xcconfig.example](Config/Local.xcconfig.example) to `Config/Local.xcconfig` (ignored by Git).
3. Fill in your `DIARY_BUNDLE_ID` and `DEVELOPMENT_TEAM` (the Mac target automatically appends `.mac`). [Config/Diary.xcconfig](Config/Diary.xcconfig) includes it automatically.

### Project Layout

| Path | Responsibility |
| --- | --- |
| `Diary/App/` | App entry point, multi-window coordination (`LibraryWindows`), shortcuts, and Folder Sync scheduling |
| `Diary/Domain/` | Civil dates, 5:00 AM day boundary, stamps, and manual/automatic sealing rules |
| `Diary/Storage/` | SQLCipher storage, mixed-script search index, batch sync merge, conflict review, and locked writing inbox |
| `Diary/Sky/` | Procedural composition, unified `FirstLight` nebula, light-dust physics, and C/Metal rendering |
| `Diary/Composer/` | UTF-16 span-based rich text, photo tiling, streaming encrypted audio, and PencilKit sketches |
| `Diary/Privacy/` | App Lock, PBKDF2 credentials, recovery keys, and 1 MiB chunk-authenticated AES-GCM media streams |
| `Diary/Transfer/` | `.diary` encrypted backup/verify/restore and cancellable PDF/plaintext exports |
| `Diary/UI/` | Shared iPhone/iPad UI, landscape spread (`PadSpread`), arc theme picker, and liquid-glass controls |
| `Diary/Mac/`, `MacTests/` | Native AppKit/SwiftUI Mac windows, Spacebar peek, dual-pane search, side-by-side reading, and Mac tests |
| `Tools/` | Offline unpacker [`unpack_diary.py`](Tools/unpack_diary.py), [archive spec](Tools/FORMAT.md), scenery baker, and icon tools |

<details>
<summary>Automated tests & cross-language archive verification</summary>

- **Xcode Tests**: Press `⌘U` to run unit and UI tests. For Photos and Files integration tests, use a simulator named `DiaryIntegration-*` with at least two sample photos in Photos.
- **Swift ↔ Python Archive Cross-Check**: With Python 3.9+ and `cryptography` installed, run `python3 -B Tools/test_archive.py` from the repository root.

</details>

---

## Performance Baseline

Measured with synthetic sample datasets on the iPhone Simulator and Mac:

| Scenario | Dataset & Conditions | Measured Result | Test Reference |
| --- | --- | --- | --- |
| **Encrypted 48 MP Preview & Zoom** | 48 MP encrypted JPEG: 1,170 px preview followed by 1,600×1,200 crop | Preview `~43 ms`, crop `~18 ms`, process peak `~68 MiB` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Multilingual & Symbol Search** | 3,650 locked days × 2,048 chars: `二〇二六`, `café`, and 10 mixed/emoji queries | Median DB query `66 – 79 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **First-Batch Search (incl. Debounce)** | 3,650 locked days × 2,048 chars, 24 runs | Single term p95 `~154 ms`, combined p95 `~187 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **200-Photo Long-Form Scroll** | Full down-and-back scroll through a 200-photo entry | `384 / 384` ready on arrival, bitmap cache peak `31.5 MiB` | [ComposerTests.swift](Tests/ComposerTests.swift) |
| **10-Year Dual-Library Folder Sync** | Two locked Mac libraries, 3,650 days + 730 assets (115 batches) | Entry- & byte-identical; `0` new files on repeat sync | [FolderSyncTests.swift](Tests/FolderSyncTests.swift) · [SynchronizationTests.swift](Tests/SynchronizationTests.swift) |
| **Ultra-HD & Panorama Detail Zoom** | Sequential dual detail tiles on 8,064×6,048 encrypted photo & 16,384×3,800 panorama | Peak process memory `98 MiB` / `111 MiB` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Return-to-Home Glow Draw** | All 6 themes, 7 visible entries, pre-rendered cache hit | Main-thread median `0.09 – 0.28 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Backup Verify & Integrity Check** | 64 MiB chunk-encrypted assets / 3,650-day archive | `123 – 129 ms` / `~275 ms`, RAM delta `< 3 MiB` | [test_archive.py](Tools/test_archive.py) |

<details>
<summary>Historical before/after optimization benchmarks (1.8.3 – 1.12.x)</summary>

- **Photo detail zoom (1.12.4)**: Switching dual detail requests to serial decoding lowered peak memory from `141 → 98 MiB` (48 MP encrypted) and `163 → 111 MiB` (unencrypted panorama), trading a modest increase in total dual-tile completion time.
- **Mixed-script search (1.12.2)**: Median DB query time across 7 mixed queries in a 3,650-day locked library dropped from `1.76–1.86 s` to `62–74 ms`.
- **Span-based rich text (1.12.1)**: On a 1,950-character sample with 20 styled spans, JSON size dropped from `28,172 → 6,910` bytes and average style extraction dropped from `2.2 → 0.31 ms`.
- **Location + photo filter (1.10.0)**: Filtering by media before text search cut query time on 3,650 locked days from `~67 ms` to `~2 ms`.
- **First-frame readiness & memory (1.8.3 vs 1.8.2, iPhone 17 Simulator)**: First launch theme picker `410 → 285 ms` (-30.5%), light home `571 → 403 ms` (-29.4%), dark home `683 → 633 ms` (-7.3%); memory after closing theme picker `142.1 → 106.2 MiB` (-25.3%).

</details>

---

## License

Original Project: **此间集 (Cijianji)**  
Original Repository: [https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)

Licensed under the [Cijianji Non-Commercial License 1.0](LICENSE). Non-commercial use, modification, and redistribution must preserve the original project name, repository link, and license notice, state major changes, and provide the corresponding complete source code free of charge under the same license. Commercial use requires prior written permission—please reach out via [Issues](https://github.com/whygugesooslim/Cijianji/issues).

Usage terms for theme artwork, icons, and overview images are defined in Section 5 of the license. Embedded fonts are licensed under [SIL Open Font License 1.1](Diary/Resources/Font-Licenses.txt); SQLCipher licensing is in [Diary/SQLCipher-LICENSE.txt](Diary/SQLCipher-LICENSE.txt).

---

## Developer's Note

Honestly, the first reason I wanted to keep a journal on my phone was simply that I suddenly felt my handwriting had turned terrible.

I used to keep paper diaries, yet picking up a pen today no longer feels the way it did back in school. If I was going to move onto a phone, I figured it at least had to be a place I enjoyed looking at and felt comfortable using. Unfortunately for me, I love reinventing the wheel—out of the tiniest personal whim, I can end up building something unexpectedly intricate. So, just to persuade myself to jot down a few lines on my phone, I built **Cijianji** on my own with the help of AI.

I keep calling it a diary, though *idle thoughts and stray notes* (*闲思杂记*) fits better: a passing feeling, a mood that needs letting out, or a small detail from an ordinary day—sometimes no more than a single sentence. Handing years of those fragments to a cloud service always left me uneasy: what if it shuts down one day? I wanted a quiet place where my words stay firmly on my own phone. In an era overflowing with AI-generated writing—ironically, I even leaned on AI to build this app and organize its documentation—it feels increasingly rare when someone still chooses to write something of their own. Even a single line is worth keeping.

For a journal to invite you in, it has to feel effortless and look good. I obsess over small things: if all I write today is *"The boat is almost at the shore,"* setting it like a long essay leaves the whole page feeling hollow. So when you come back to read a short note, the type gently grows larger and settles lower on the page; add a photograph beneath it, and the text steps back to its normal size while multiple photos arrange themselves in their original order and proportions. Even a single sentence should make a page you want to linger on.

The home screen follows the same instinct. I wanted it to stand on its own as a wallpaper, with entries tucked quietly inside clouds, starlight, and water—no prominent buttons in sight. Spread two fingers to write; pinch to step out to the month or year. Hold empty space and fine motes of light (*light dust*) drift in from every direction to reveal where your days are resting. Once you start writing, earlier paragraphs and toolbar icons gently recede so only the sentence under your cursor stays bright. Nothing should interrupt the thought of that moment.

Most of my own writing happens after midnight. By the time the day settles down and I lie in bed, the clock has usually crossed zero—yet in my head, I am still writing about the day that just ended. That is why starting a note before 5:00 AM defaults to yesterday's page: lines written at 00:43 on the 15th stay on the 14th, while the small stamp underneath honestly reads `15 · 00:43`. I love that tiny line. Flipping back years from now, glancing at the stamps across a run of entries, I will probably laugh: *midnight again? I really did love brooding late at night.*

As for why only today and yesterday remain editable while older days automatically seal into read-only pages, that comes from a small fear of my own. Re-reading something from a few days ago often feels embarrassing enough to delete on impulse; yet read those exact same words years later, and they turn out to be precious. Let what was written stay written, and leave unwritten days empty—respect who you were then, with no regrets.

While crafting the six themes, I kept returning to the feeling that time moves like a river, and sometimes like a dream—from the pale daylight scenes of *Daybreak Nebula*, *Clouds at Dawn & Dusk*, and *River of Dreams*, to the night skies of starlight and fleeting fragments. After years of writing here, scrolling backward might feel like drifting upstream along that river, picking up a single glimmering piece and meeting yourself from another year.

And why the name **Cijianji** (*此间集*)? *Cijian* means both *right here, right now* and a small world belonging solely to yourself—*of all the vastness of heaven and earth, I claim this small corner*. Write a little today, a little tomorrow; over time, without ever setting out to write a book, the days naturally gather into a volume (*ji*).

Of course, there is one more reason: I just think the three characters **此间集** sound lovely together.
