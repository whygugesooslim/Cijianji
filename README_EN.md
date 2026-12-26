[中文](README.md) · English

# Cijianji (此间集)

> Of all the vastness of heaven and earth, I claim this small corner. Never intending a book, the days gather into a volume.

**Cijianji** is a journal for text, photos, voice recordings, and sketches. Browse by date across six landscapes or search by text, caption, or place. Your entries stay on your device by default.

**iPhone, iPad and Mac source preview · 1.15.0 (49)**　[Build instructions](#build-from-source) · [Release notes](https://github.com/whygugesooslim/Cijianji/releases/tag/v1.15.0-preview.2) · [Stable iPhone release](https://github.com/whygugesooslim/Cijianji/releases/latest)

- **iPhone**　Spread two fingers to start writing. Hold a quiet spot in the sky and watch the light gather around days with entries. Slide toward a star and lift to read.
- **iPad**　In landscape, spread two fingers or tap the sky and choose the quill to write. Insert a sketch as you go. Pin an entry while reading, then open another day or write alongside it. Tap the date to switch pages in a narrow window.
- **Mac**　Point to a star and hold Space to read. Release to return. Press `⌘F` to search and use the arrow keys to move between results. A wide window shows the matching sentence beside the results. Press Return for the full entry. Shift-click a star to keep it open alongside another day. Use `⌘N` to write and `⌘↩` to finish.

All three apps share the Daybreak Nebula sky and the same journal format. Each window remembers its own reading position. One window at a time can write to a local library. Folder Sync transfers encrypted entries, attachments and the information needed to merge them.

[Core Experience](#core-experience) · [Privacy, Sync & Backup](#privacy-sync--backup) · [Build from Source](#build-from-source) · [Performance Baseline](#performance-baseline) · [License](#license) · [Developer's Note](#developers-note) · [Releases](https://github.com/whygugesooslim/Cijianji/releases)

<p align="center">
  <a href="Screenshots/ipad-writing.webp"><img src="Screenshots/ipad-writing.webp" width="49%" alt="Writing beside a recording with the onscreen keyboard open on iPad"></a>
  <a href="Screenshots/mac-search.webp"><img src="Screenshots/mac-search.webp" width="49%" alt="Finding a passage in a Mac window with the matching sentence beside the results"></a>
  <br>
  <sub>iPad in landscape · Search and read on Mac (sample entries)</sub>
</p>

![Overview of Cijianji's home screen, theme picker, writing, reading, month and year views, and six themes](Screenshots/overview.webp)

---

## Core Experience

The examples below show the iPhone app. Home, light trails, theme selection, calendar views, writing and reading were captured in 1.15.0. Some media, settings and gesture examples come from earlier releases.

### Six Worlds & Intuitive Gestures

The home screen has no persistent buttons. Days with entries glimmer in the clouds, stars and water. Tap a light to open a day. Hold empty space to see broad streams of dust taper into fine threads as they reach the stars. Slide to a light and lift to read.

- **Spread to write**. Spread two fingers on the home screen to start writing. Your work saves automatically. Tap **Done** to read the entry or the quill in the upper right to continue writing.
- **Swipe between entries**. Swipe left for earlier entries and right for later ones. Days without entries are skipped. The date, text, and stamps follow your finger while the background stays still. You can pause or reverse direction mid-swipe.
- **Pinch to zoom out**: Pinch once for the **Month** overview (tap any date to read directly; close to return to that month), and pinch again for the **Year** overview.
- **Tap empty space**: Reveal themes, search, and a random memory. Long-pressing the app icon on the Home Screen also offers quick actions for writing, searching, and revisiting a random day.

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="Daybreak Nebula at rest"></a>
  <a href="Screenshots/light-dust.webp"><img src="Screenshots/light-dust.webp" width="32%" alt="Light gathering around entries in Daybreak Nebula"></a>
  <a href="Screenshots/night-dust.webp"><img src="Screenshots/night-dust.webp" width="32%" alt="Light trails in the Milky Way"></a>
  <br>
  <sub>Daybreak Nebula · Gathering light · Milky Way</sub>
</p>

<details>
<summary>Month & year view screenshots</summary>

<p align="center">
  <a href="Screenshots/month.webp"><img src="Screenshots/month.webp" width="40%" alt="Dates arranged in month view"></a>
  <a href="Screenshots/year.webp"><img src="Screenshots/year.webp" width="40%" alt="Months arranged in year view"></a>
  <br>
  <sub>Month view · Year view</sub>
</p>

</details>

### Writing, Time & Sealing

Multiple notes written on the same day flow together chronologically, each closing with its own quiet timestamp and optional city or place name.

- **Before 5:00 AM still belongs to yesterday**: Writing between midnight and 4:59 AM defaults to yesterday's page (unless yesterday is already sealed), while the passage stamp faithfully records the actual local time. Tap the header date while editing to switch between today and yesterday or delete an unsealed day; tap a stamp to move a passage across unsealed days while keeping its original timestamp.
- **No regrets (sealing)**: Today and yesterday remain editable; older days seal automatically into read-only pages. Press and hold **Done** until the ring completes to seal an entry early. Any passages added later after sealing are kept alongside the original for comparison.
- **Text, photos, voice & sketches**: Tap `+` to weave in—or post standalone—photos, voice notes, and drawings.
  - **Text**: Tap `Aa` for headings, ink tones, font sizes, and inline styles. Short text-only notes automatically scale up with generous breathing room when read.
  - **Photos** — Adjacent photos without captions in the same passage keep their order and aspect ratios in the layout. Long-press to add a caption, reorder photos, or split and merge groups. Tap for a full-screen view, then zoom and pan to see details.
  - **Audio**. Drag along the waveform to seek or swipe vertically to scroll. Calls and headphone disconnections pause playback. Tap the waveform to resume. If saving is interrupted after a recording ends, Cijianji adds it to the original day the next time you open and unlock the app. If recovery is incomplete, the app keeps the available files separately on the device and lets you know.
  - **Sketches**: Dedicated canvas with color, stroke width, eraser, and undo; long-press to add or edit captions.

<p align="center">
  <a href="Screenshots/writing.webp"><img src="Screenshots/writing.webp" width="32%" alt="Writing with the keyboard open"></a>
  <a href="Screenshots/reading.webp"><img src="Screenshots/reading.webp" width="32%" alt="Reading a short entry about a walk by the river"></a>
  <a href="Screenshots/photos-audio.webp"><img src="Screenshots/photos-audio.webp" width="32%" alt="Automatically tiled photos with caption and audio waveform"></a>
  <br>
  <sub>Writing · Reading · Photos & voice</sub>
</p>

<details>
<summary>More typography & media layouts</summary>

<p align="center">
  <a href="Screenshots/short-note.webp"><img src="Screenshots/short-note.webp" width="32%" alt="Type scale and whitespace for a single sentence"></a>
  <a href="Screenshots/voice-note.webp"><img src="Screenshots/voice-note.webp" width="32%" alt="Inline voice player between paragraphs"></a>
  <a href="Screenshots/long-note.webp"><img src="Screenshots/long-note.webp" width="32%" alt="Long-form entry with headings"></a>
  <br>
  <sub>Short note · Text & voice · Long form</sub>
</p>

</details>

### On This Day & Combined Search

Two ways back into your past—serendipity and precision:

- **On This Day**: Whenever past years hold entries for today's date, tapping empty space reveals an **On This Day** prompt starting with the most recent year. Swipe across years or jump from the footer; once read for the day it quietly tucks away and remains accessible from an empty search panel.
- **Combined Search**: Searches body text, photo/sketch captions, cities, places, and post-seal additions, with filters for a full year, custom date range, and media type (**All / Photos / Audio / Sketches**).

| Query | Matches |
| --- | --- |
| `杭州 雨` | Space-separated terms that must all appear on the same day (even across different passages or location stamps) |
| `杭州 雨 -西湖` | Matches above while excluding days containing `西湖` |
| `下雨` | Exact phrase matches first, followed by ordered Chinese character matches separated by up to three characters |
| `“下雨”` | Find the exact phrase using straight or curly double quotes |
| `！？` | Find these two punctuation marks together |
| `雨 -😊` | Find days that mention rain (雨) and exclude any day containing 😊 |
| `二〇二六 café` | Find days containing both `二〇二六` and `café`. The second term also matches `Cafe` and `CAFÉ`. |

<details>
<summary>More filtering details</summary>

- Tap the calendar icon to pick a full year or an inclusive start–end date range.
- Leave the search field empty and pick **Photos** or **Sketches** to browse each day's first caption without decoding full images.
- Longer searches show a progress message below the search field. Each result condenses line breaks into spaces and highlights the matching text.

</details>

### Themes & Typography

Three light scenes (*Daybreak Nebula*, *River of Dreams*, *Clouds at Dawn & Dusk*) and three dark scenes (*Starlight*, *Silent Milky Way*, *Fleeting Fragments*) sit along a subtle bottom arc. On *River of Dreams*, tap the water or title again to toggle between **Ripples** and **Glass** finishes; *Clouds at Dawn & Dusk* tints its light gap according to the local time of that day's first entry.

Long-press **Themes** from the home menu—or tap the gear icon in the theme picker—to open Settings, preview body fonts (default handwritten Kai, Classic, Song, and thin PingFang), and configure automatic light/dark switching or per-switch randomization.

<p align="center">
  <a href="Screenshots/theme-arc.webp"><img src="Screenshots/theme-arc.webp" width="32%" alt="Daybreak Nebula centered on the bottom arc"></a>
  <a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp"><img src="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp" width="32%" alt="River of Dreams transitioning between ripples and glass facets"></a>
  <a href="Screenshots/theme-fragments.webp"><img src="Screenshots/theme-fragments.webp" width="32%" alt="Fleeting Fragments dark theme preview"></a>
  <br>
  <sub>Daybreak Nebula · River of Dreams (earlier surface demo) · Fleeting Fragments</sub>
</p>

<details>
<summary>All six home screen themes</summary>

<p align="center">
  <a href="Screenshots/daybreak.webp"><img src="Screenshots/daybreak.webp" width="32%" alt="Daybreak Nebula light nebula and fine stars"></a>
  <a href="Screenshots/clouds.webp"><img src="Screenshots/clouds.webp" width="32%" alt="Clouds at Dawn & Dusk"></a>
  <a href="Screenshots/river.webp"><img src="Screenshots/river.webp" width="32%" alt="River of Dreams water surface"></a>
  <br>
  <sub>Daybreak Nebula · Clouds at Dawn & Dusk · River of Dreams</sub>
</p>

<p align="center">
  <a href="Screenshots/starlight.webp"><img src="Screenshots/starlight.webp" width="32%" alt="Starlight dark nebula"></a>
  <a href="Screenshots/milky-way.webp"><img src="Screenshots/milky-way.webp" width="32%" alt="Silent Milky Way"></a>
  <a href="Screenshots/fragments.webp"><img src="Screenshots/fragments.webp" width="32%" alt="Fleeting Fragments"></a>
  <br>
  <sub>Starlight · Silent Milky Way · Fleeting Fragments</sub>
</p>

</details>

---

## Privacy, Sync & Backup

You can use Cijianji without an account. App Lock and encrypted backups share one recovery key. Folder Sync uses its own recovery key.

| Layer | Storage / Transport | Encryption & Credentials | Highlights |
| --- | --- | --- | --- |
| **App Lock** | Local SQLCipher DB + chunk-encrypted media | Passcode / Face ID / Dual-factor + **App Lock Recovery Key** | Hides past entries while allowing **locked isolated writing** that merges upon next unlock |
| **Folder Sync** | User-chosen dedicated empty folder (e.g., iCloud Drive) | Client-side encrypted batches + **Dedicated Sync Recovery Key** | Never uploads local DB or keys; merges offline edits & preserves sealed conflicts side by side |
| **Encrypted Backup** | Single `.diary` archive file | Shares the **App Lock Recovery Key** (32 hex chars) | Full-stream integrity verification, non-destructive missing-day restore, and missing-asset repair |
| **Offline Unpack & Export** | In-app plaintext export / Desktop CLI | Open format + [`Tools/unpack_diary.py`](Tools/unpack_diary.py) | Unpacks to daily Markdown + `media/` + JSON with only Python—no app, Apple ID, or network needed |

> **Important**: The App Lock/Backup Recovery Key (8 groups × 4 chars) and the Folder Sync Recovery Key (8 groups × 8 chars) are completely independent and **shown only once upon creation**. Store them safely apart from your backups.

<details>
<summary>App Lock, unlock modes & writing while locked</summary>

- **Unlock modes**: Choose a journal passcode (6-digit, custom numeric, or alphanumeric), Face ID quick unlock (with passcode fallback), or Face ID + passcode dual verification. The screen masks immediately on backgrounding and locks after 1 minute by default (configurable in Settings).
- **Viewing history** — The device stores the dates lit up on the river and the date you last opened **On This Day** in your local library. App Lock encrypts these details with your entries and clears them from memory when the app locks.
- **Writing while locked**: When locked, past entries disappear from the home screen, yet anyone holding the unlocked iPhone can still spread two fingers to write a new entry. Tapping **Done** lets you review and edit only the current session; leaving hides it until unlock, when the separately encrypted inbox merges into the proper day (or saves alongside if that day is sealed).
- **Emergency access & reset**: After re-enrolling Face ID, unlock once with your journal passcode and re-authorize Face ID. If biometrics fail or you forget your passcode, iOS device authentication paired with your full recovery key grants access or resets the passcode.

<p align="center">
  <a href="Screenshots/theme-settings.webp"><img src="Screenshots/theme-settings.webp" width="32%" alt="Gear icon in the theme picker opens Settings"></a>
  <a href="Screenshots/settings.webp"><img src="Screenshots/settings.webp" width="32%" alt="Settings screen reference"></a>
  <a href="Screenshots/app-lock.webp"><img src="Screenshots/app-lock.webp" width="32%" alt="Passcode type options for App Lock"></a>
  <br>
  <sub>Settings entry · Settings & storage reference · Passcode types</sub>
</p>

</details>

<details>
<summary>Folder Sync setup & merge behavior</summary>

Choose the same dedicated folder on each device. You can use a folder in iCloud Drive. Folders in On My iPhone or On My iPad stay on that device.

1. On iPad or iPhone, open **Settings → Folder Sync**. On Mac, open **此间 → 资料与同步…**. Create and choose a **dedicated empty folder** on the first device.
2. Record the Sync Recovery Key (8 groups × 8 characters) in order, complete the confirmation check, and enable sync.
3. Once your cloud drive syncs the folder to another device, select the same folder there and enter the same Sync Recovery Key.

**How entries merge**

- Text, captions, tombstones, and attachments are encrypted locally before writing; each device maintains its own local database and search index.
- Sync checks run automatically on launch, foregrounding, unlock, and finishing an entry, or manually via **Sync Now**. Delivery latency between devices depends on your cloud drive provider.
- Passages written on different devices for the same day appear in the order you wrote them. After you seal an entry, later edits from another device are kept separately for comparison. If two sealed versions conflict, Cijianji keeps both the local copy and the copy in the sync folder and defers merging that day.
- If two devices edit the same passage offline, or one edits it while the other deletes it, the app keeps the conflicting versions and their original media. Other days continue syncing. Open **核对异稿** to review a day. For an unsealed entry with a known history, **保留各稿** lets you keep the distinct versions. An edit survives a concurrent deletion.
- Version 1.14.8 and earlier use a compatible folder format but lack this protection for unsealed passages. Until every device runs 1.15.0, avoid editing or deleting the same passage concurrently on different devices.
- Sync runs in batches of complete days. A missing attachment or a damaged batch can wait while other entries sync. Once the files are repaired or restored, sync again to bring in the remaining entries.
- Turning sync off keeps your entries on the device and in the folder. The device keeps the sync key so you can reconnect to the same folder. Turn sync off before switching folders.
- To remove saved keys, turn sync off and tap **忘记本机保存的同步密钥**. You can forget the most recent folder’s key or all sync keys on this device. To reconnect, enter the corresponding Sync Recovery Key.

**Organizing the sync folder**

Under Folder Sync, choose **整理同步文件夹** and then **整理旧批次**. Cijianji verifies the replacement batches before removing the ones they supersede. It also removes temporary sync files it recognizes, provided both the creation date and the last modification date are more than 30 days old.

For attachments that no entry has referenced in over 30 days, choose **同时移出未引用附件…** and select a separate empty folder. Cijianji copies the encrypted files there and verifies them before removing them from the sync folder.

</details>

<details>
<summary>Encrypted backups, exports & desktop offline unpacker</summary>

Open **Settings → Encrypted Backup & Restore** to export, verify, or restore a `.diary` backup. Use the recovery key you had when you created that backup.

| Action | Behavior |
| --- | --- |
| Export Encrypted Backup | Packs all entries and original media into a single AES-256-GCM authenticated `.diary` file |
| Verify Backup | Authenticates every chunk to EOF and reports day/asset counts without touching local data |
| Restore Backup | Adds missing days, keeps existing entries on the device, and lists dates that differ from the backup. |

Under **Local Storage**, run **Check Integrity** and use **Repair Missing Attachments** to recover missing originals from a backup. Both restore and repair report differences in seal times and deletion history even when the text is identical.

In **Export Journal**, select one entry, several entries, a date range, or your entire collection. **Journal PDF** shows each recording as a waveform with its duration. Choose **Text & Original Media** to keep playable audio, or **Plain Text** for text alone. Exports are unencrypted, and original photos retain their capture metadata.

Backups and exports read one day at a time in the background. If you save changes during the process, Cijianji keeps your edits and discards the unfinished output. You can cancel a PDF export while Cijianji is laying out long passages or rows of photos.

**Unpack offline on any computer (no app, Apple ID, or internet required)**

With Python 3.9+, run from `Tools/` (use `py` instead of `python3` on Windows):

```sh
python3 -m pip install cryptography
python3 unpack_diary.py journal.diary --verify
python3 unpack_diary.py journal.diary --output my-journal --json
```

Enter your recovery key at the hidden prompt. Output includes daily `YYYY-MM-DD.md` files (with headings, inline styles, embedded photos/sketches, and audio links into `media/`) plus an optional `journal.json`. See [Tools/FORMAT.md](Tools/FORMAT.md) for the full binary specification.

</details>

---

## Build from Source

Use a separate app identifier, sample entries and a new dedicated folder for the preview. Hardware testing with Apple Pencil, Mac signing with a personal team and a three-device iCloud Drive trial are still pending.

Use Xcode 26.3 or later on a Mac with Swift 6. Targets require iPadOS 26, macOS 26, or iOS 26 or later. To check out this preview, run

```sh
git clone --branch v1.15.0-preview.2 --single-branch https://github.com/whygugesooslim/Cijianji.git
cd Cijianji
open Diary.xcodeproj
```

Choose a scheme and destination in Xcode and press `⌘R`. The first build fetches [SQLCipher.swift 4.22.0](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0).

| Platform | Scheme | Destination |
| --- | --- | --- |
| iPad | `Diary` | iPad Simulator or a provisioned iPad |
| Mac | `DiaryMac` | My Mac |
| iPhone | `Diary` | iPhone Simulator or a provisioned iPhone |

Xcode runs the [scenery builder](Tools/Scenery/bake.sh) for iPad and iPhone. The [Mac icon tool](Tools/mac_icon.py) creates the desktop icon from the same daylight artwork.

The simulator needs no signing setup. For a physical device or a Mac build that uses the system keychain, sign in to Xcode, copy the [signing template](Config/Local.xcconfig.example) to `Config/Local.xcconfig`, and fill in `DIARY_BUNDLE_ID` and `DEVELOPMENT_TEAM`. The Mac target appends `.mac` automatically. The [project configuration](Config/Diary.xcconfig) reads this local file. Choose a separate identifier for the preview to keep it apart from your everyday journal.

### Project Layout

| Path | Responsibility |
| --- | --- |
| `Diary/App/` | App entry point, state coordination, and Folder Sync wiring |
| `Diary/Domain/` | Journal domain models, 5:00 AM day boundary, stamps, and sealing rules |
| `Diary/Storage/` | SQLCipher persistence, search index, sync merge engine, and locked writing inbox |
| `Diary/Sky/` | Procedural composition, light-dust physics, and Metal/offscreen rendering for all six themes |
| `Diary/Composer/` | Span-based rich text, photo tiling, audio recording/playback, and drawing canvas |
| `Diary/Privacy/` | App Lock, recovery keys, and 1 MiB chunk-authenticated media encryption |
| `Diary/Transfer/` | `.diary` encrypted backup/restore and PDF/plaintext export |
| `Diary/UI/` | Home screen, month/year overviews, reading/writing transitions, and settings sheets |
| `Diary/Mac/` and `MacTests/` | Native macOS windows, writing, search, and focused tests |
| `Tools/` | Offline unpacker [`unpack_diary.py`](Tools/unpack_diary.py), [archive spec](Tools/FORMAT.md), and scenery baker |

<details>
<summary>Running automated tests</summary>

- Press `⌘U` in Xcode to run unit and UI tests. For Photos and Files integration tests, use a simulator whose name starts with `DiaryIntegration-` containing at least two sample photos.
- With Python 3.9+ and `cryptography` installed, run `python3 -B Tools/test_archive.py` from the repository root to cross-verify Swift-generated `.diary` archives against the Python unpacker.

</details>

---

## Performance Baseline

The following measurements use sample data on the iPhone Simulator and on a Mac.

| Scenario | Dataset & Setup | Measured Result | Test Reference |
| --- | --- | --- | --- |
| **Encrypted photo preview and zoom (1.14.7)** | iPhone Simulator, 48 MP JPEG. Loaded a 1,170-pixel-wide preview followed by a 1,600 × 1,200 crop. | About 43 ms for the preview and 18 ms for the crop. The test process peaked at about 68 MiB. | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Multilingual search (1.14.6)** | iPhone Simulator, 3,650 encrypted days with 2,048 characters plus common symbols per day. Three runs per query. | Median query time was 73 ms for `二〇二六` and 79 ms for `café`. | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Scrolling through photos (1.14.4)** | Scrolled to the end of an entry with 200 photos and back to the top | Photos were ready all 384 times they came into view. Peak bitmap cache size was `31.5 MiB` | [ComposerTests.swift](Tests/ComposerTests.swift) |
| **Mixed search (1.14.2)** | 3,650 encrypted days with 2,048 characters plus common symbols per day. Ten queries including `iPhone拍照`, `5公里`, `！？` and `😊`, three runs each | Median database query times ranged from `66 to 77 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **First-batch search latency** | 3,650 days × 2,048 chars (locked), 24 runs (incl. debounce) | Single term p95 `~154 ms`, combined `~187 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Folder Sync** | Two locked Mac libraries, 3,650 days + 730 assets (115 batches) | Entry- & byte-identical; 0 extra files on repeat sync | [FolderSyncTests.swift](Tests/FolderSyncTests.swift) · [SynchronizationTests.swift](Tests/SynchronizationTests.swift) |
| **High-resolution photo zoom (1.12.4)** | Two detail tiles loaded in sequence for each image, an 8,064 × 6,048 encrypted photo and a 16,384 × 3,800 panorama | Peak process memory of `98 MiB` and `111 MiB`, respectively | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Home screen glow draw** | All 6 themes, 7 visible entries, pre-rendered cache hit | Main-thread median `0.09–0.28 ms` | [PerformanceTests.swift](Tests/PerformanceTests.swift) |
| **Backup verify & integrity check** | 64 MiB encrypted assets (1 MiB chunks) / 3,650-day archive | `123–129 ms` / `~275 ms`, RAM delta `< 3 MiB` | [test_archive.py](Tools/test_archive.py) |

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
