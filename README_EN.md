<div align="center">

[中文](README.md) · English

# Cijianji (此间集)

**Of all the vastness of heaven and earth, I claim this small corner. I never set out to write a book. The days just gathered into one.**

A few lines, a photo, a voice recording, a sketch. The days you write about appear among clouds, stars, and ripples on the water.<br>
Cijianji is a personal journal for iPhone, iPad, and Mac. Entries stay on your device by default. There’s no account to create in the app.

**2.0.4 (build 54)** · [Source on main](https://github.com/whygugesooslim/Cijianji/tree/main) · [Download source ZIP](https://github.com/whygugesooslim/Cijianji/archive/refs/heads/main.zip) · [Build from source](#build-from-source)

<p>
  <img src="https://img.shields.io/badge/Platforms-iOS%2026+%20%7C%20iPadOS%2026+%20%7C%20macOS%2026+-2E465E?style=flat-square" alt="iOS 26+ | iPadOS 26+ | macOS 26+">
  <img src="https://img.shields.io/badge/Stack-Swift%206%20%C2%B7%20Metal%20%C2%B7%20SQLCipher-4A6075?style=flat-square" alt="Swift 6 · Metal · SQLCipher">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Non--Commercial%201.0-6B7B8C?style=flat-square" alt="Cijianji Non-Commercial License 1.0"></a>
</p>

[Three platforms](#three-platforms) · [Themes and gestures](#themes-and-gestures) · [Writing and sealing](#writing-and-sealing) · [Search and memories](#search-and-on-this-day) · [Privacy and backups](#privacy-sync-and-backups) · [License](#license) · [Developer’s note](#developers-note)

</div>

![Overview of Cijianji 1.15.0: Daybreak Nebula home screen, theme arc, light dust, writing, photos & voice, month view, year view, and all six themes](Screenshots/overview.webp)

<sub>The overview and screenshots show sample entries from earlier builds. The gesture demos are also from earlier versions.</sub>

## Build from source

The `main` branch contains all three platforms. On a Mac with **Xcode 26.3 or later**, extract the source ZIP and open [Diary.xcodeproj](Diary.xcodeproj), or clone the repository.

```sh
git clone --branch main https://github.com/whygugesooslim/Cijianji.git
cd Cijianji
open Diary.xcodeproj
```

| Platform | Xcode scheme | Destination |
| --- | --- | --- |
| iPhone and iPad | `Diary` | An iPhone or iPad simulator or device running iOS 26+ or iPadOS 26+ |
| Mac | `DiaryMac` | My Mac, running macOS 26 or later |

Choose the scheme and destination, then press `⌘R`. Both apps depend on [DiaryDomain](DiaryDomain/Package.swift), a local Swift package in this repository. It handles dates, individual passages, sealing, and merging. Keep the package next to the Xcode project. Xcode resolves it locally and downloads [SQLCipher.swift](https://github.com/sqlcipher/SQLCipher.swift/tree/4.22.0) on the first build. Both schemes [generate theme previews](Tools/Scenery/bake.sh) automatically. The Mac scheme also [generates the app icon](Tools/mac_icon.py).

For Mac Release builds, select your development team in Xcode and use Apple Development signing from that team for both the app and SQLCipher (in tests with Xcode 26.3, ad hoc signing worked for the default Debug build but prevented Release from loading SQLCipher at launch).

**When updating, keep the original bundle identifier, signing team, keychain entitlements, and compilation conditions, including `DIARY_MAC_LOCAL_KEYCHAIN` if previously set.** Before updating, export and verify an encrypted backup in the installed app and make sure you have the matching recovery key.

<details>
<summary>First install and Mac keychain settings</summary>

The iPhone and iPad simulators need no personal signing configuration. To sign with your own team, sign in to your Apple Account in Xcode, copy [Config/Local.xcconfig.example](Config/Local.xcconfig.example) to `Config/Local.xcconfig`, and set `DIARY_BUNDLE_ID` and `DEVELOPMENT_TEAM`. The [project configuration](Config/Diary.xcconfig) loads this local file. The Mac target appends `.mac` to the bundle identifier.

For a first local Mac build, select `DiaryMac` and My Mac, then press `⌘R`. Folder sync needs no extra build settings. By default, the app stores the sync key in the data protection keychain if the signed app has a keychain access group or application identifier entitlement. With neither, it uses the login keychain. Builds with `DIARY_MAC_LOCAL_KEYCHAIN` set continue to use the login keychain. The app reports unreadable entitlements and never switches keychains after a read or write failure. Quick unlock requires both available biometrics and access to the data protection keychain.

If initial setup was interrupted and the folder already contains `Cijian.sync`, choose “Join Existing Sync” (加入已有同步) and select the same folder. If prompted, enter all eight groups of the original sync recovery key. The backup recovery key is separate.

</details>

<details>
<summary>Tests included in the repository</summary>

Press `⌘U` in Xcode to run the selected scheme’s tests. `Diary` includes [unit tests](Tests/) and [UI tests](UITests/). `DiaryMac` includes [Mac tests](MacTests/).

[System photo and file picker tests](UITests/IntegrationTests.swift) run only on a dedicated simulator whose name starts with `DiaryIntegration-`. Before testing the photo picker, add at least two synthetic images to the simulator’s Photos library. [iPad rotation tests](UITests/PadTests.swift) also require an iPad simulator with that name prefix.

Run `swift test --package-path DiaryDomain` from the repository root to test the [journal rules](DiaryDomain/Tests/) separately. On a Mac with the Python dependency described below, run `python3 -B Tools/test_archive.py` to [check that Python can read backups written by Swift](Tools/test_archive.py).

</details>

<details>
<summary>Historical performance samples</summary>

These measurements used synthetic data. See the [earlier performance baseline](https://github.com/whygugesooslim/Cijianji/blob/86d948f4b05b05b59bbb44d8a094c9f54b430a3f/README_EN.md#performance-baseline) for more examples.

- **1.14.4, iPhone simulator.** The test stored 200 copies of a 900 × 675 pixel JPEG in a library with App Lock enabled. It scrolled in steps to the bottom and back once, using a 393 × 852 point viewport at 3× scale. Images were ready on all 384 occasions when they entered the viewport. The bitmap cache peaked at about 31.5 MiB.
- **1.15.0 (build 49), Mac debug build.** Two simulated windows shared an isolated library. One sealed a draft containing 240 PNGs, each 64 × 64 pixels. The other read an uncached text-only entry. After the app began checking originals asynchronously, **the second window’s read latency** fell from 57.60 to 0.24 ms with App Lock on and from 39.70 to 0.21 ms with it off. Each value is the median of three runs under the same conditions before or after the change.

</details>

## Three platforms

Each window remembers where you left off. Only one window at a time can write to a given local library. If you start writing in one window and try to write in another, the app brings the first window forward.

- **iPhone.** Spread two fingers to start writing. When reading, swipe left for an earlier entry or right for a later one. Empty days are skipped.
- **iPad.** Pin an earlier entry on the left while you write on the right. In a narrow window, tap a date to switch between pages. You can sketch directly in an entry.
- **Mac.** Hover over a star and hold Space for a quick look. Release to return to the sky or press Return to keep reading. Shift-click an entry to pin it for comparison.

<p align="center">
  <a href="Screenshots/showcase-platforms.webp"><img src="Screenshots/showcase-platforms.webp" width="100%" alt="Three-platform showcase: iPad landscape spread (top-left), Mac dual-pane search (top-right), Mac side-by-side comparison (bottom-left), iPad single-page writing (bottom-right)"></a>
  <br>
  <sub>Top-left: iPad spread · Top-right: Mac dual-pane search · Bottom-left: Mac side-by-side reading · Bottom-right: iPad writing</sub>
</p>

<details>
<summary>Mac keyboard shortcuts</summary>

| Shortcut | Action |
| --- | --- |
| `⌘N` / `⌘↩` | Start writing / Finish editing |
| `⇧⌘N` | Open another window |
| `⌘F` | Search. Use the up and down arrows to preview matches, then press Return to open an entry |
| `⌘Y` / `⇧⌘T` | Browse by month or year / Choose a theme |
| `←` / `→` | Turn a page, or skip five seconds back or forward when the audio waveform has focus |
| `⇧⌘P` / `⇧⌘I` | Pin the entry you’re reading / Add photos while writing |
| `⇧⌘L` | Lock now if App Lock is enabled |
| `Esc` | Go back |

</details>

## Themes and gestures

Tap an empty spot to choose a theme, search, or open a random entry. On iPad and Mac, the quill also opens the editor. In *Daybreak Nebula* and the three night skies, press and hold an empty spot to see fine specks of light gather around the days you’ve written about. Slide slowly toward a glow and lift your finger to read. Move away to cancel.

<p align="center">
  <a href="Screenshots/showcase-sky-dust.webp"><img src="Screenshots/showcase-sky-dust.webp" width="96%" alt="Daybreak Nebula and the gathering light in the day and night skies"></a>
  <br>
  <sub>Daybreak Nebula · Gathering light by day · Silent Milky Way at night</sub>
</p>

On the iPhone or iPad home screen, pinch once for the month and again for the year. Tap a month to see its days, then tap a date to read that entry.

<details>
<summary>Month and year views, with gesture demos</summary>

<p align="center">
  <a href="Screenshots/showcase-calendar.webp"><img src="Screenshots/showcase-calendar.webp" width="72%" alt="Month view with dates and year view with calligraphic month labels"></a>
  <br>
  <sub>Month view · Year view</sub>
</p>

Earlier demos · [Arc theme picker](https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/theme-arc.webp) · [Spread to write](https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/spread-to-write.webp) · [Continuous pinch zoom](https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/pinch-calendar.webp)

</details>

## Writing and sealing

Each day has one entry. You can come back to it several times. Each passage keeps the local time when you started it, along with an optional city or place. The app saves as you pause. Tap Done to read or the quill to keep writing.

- **After midnight.** When you start a new writing session without choosing a date, the default is yesterday before 5 a.m. local time and today from 5 a.m. onward. If that day is sealed, the app tries the other day. If you choose a date, the app respects that choice. A session already in progress stays on the same page at 5 a.m.
- **Editing and sealing.** You can edit or delete unsealed entries for today and yesterday. When both are editable, tap a passage’s timestamp to move it to the other day. Older entries become read-only automatically. To seal a day early, hold Done until the ring fills.
- **Photos and sketches.** Adjacent photos without captions in the same passage are arranged in order, preserving their proportions. Press and hold to reorder them or add captions. Sketches are saved as transparent PNGs with the blank space intact.
- **Audio.** `AVAudioRecorder` records to a temporary file. On iPhone and iPad, the file uses the system’s Complete Protection setting. When recording ends, the app saves the audio to the library in chunks. With App Lock on, it encrypts each chunk as it saves it and decrypts it on demand during playback. If saving is interrupted, the app tries to recover the recording when it regains access to the library.

<p align="center">
  <a href="Screenshots/showcase-writing.webp"><img src="Screenshots/showcase-writing.webp" width="96%" alt="Writing page, reading layout, and tiled photos with captions and audio waveform"></a>
  <br>
  <sub>Writing · Reading · Photos, captions and audio</sub>
</p>

<details>
<summary>Short notes, recordings, and longer entries</summary>

<p align="center">
  <a href="Screenshots/showcase-typography.webp"><img src="Screenshots/showcase-typography.webp" width="96%" alt="A short note, a voice recording alongside text, and a longer entry"></a>
  <br>
  <sub>Short note · Text and audio · Long entry</sub>
</p>

</details>

## Search and On This Day

If you’ve written on this date in past years, tap an empty spot on the home screen to find **On This Day**. Open the most recent year or jump to a particular one. Once you’ve read it, the prompt disappears for the day. Clear the search field and filters to see it again.

Search covers text, captions, cities, and places on both the original page and any additional page. You can filter by year, date range, or media type. Filters also work without keywords.

| Try typing | What you’ll find |
| --- | --- |
| `杭州 雨 -西湖` | Days that mention both Hangzhou (杭州) and rain (雨) but omit West Lake (西湖). The city and the text can match different terms |
| `下雨` | Exact matches first, then phrases such as `下了一夜雨` with up to three intervening Chinese characters in total |
| `“下雨”` | Only the exact phrase `下雨` |

<p align="center">
  <a href="Screenshots/showcase-search.webp"><img src="Screenshots/showcase-search.webp" width="100%" alt="iPhone search sheet with On This Day on the left and Mac dual-pane search with live preview on the right"></a>
  <br>
  <sub>iPhone search sheet & On This Day · Mac dual-pane search & live preview</sub>
</p>

## Themes and typography

Choose from three daylight scenes (*Daybreak Nebula*, *River of Dreams*, *Clouds at Dawn & Dusk*) and three night skies (*Starlight*, *Silent Milky Way*, *Fleeting Fragments*). Follow the system’s light and dark appearance or pick a random theme each time. With *River of Dreams* selected, tap the water or the title again to switch between Ripples and Glass.

Open settings with the gear in the theme picker to preview handwritten Kai, the original typeface, Song, or light PingFang. Your font choice only affects the display on this device.

<p align="center">
  <a href="Screenshots/showcase-theme-picker.webp"><img src="Screenshots/showcase-theme-picker.webp" width="72%" alt="Daybreak Nebula arc picker and Fleeting Fragments dark theme picker"></a>
  <br>
  <sub>Daybreak Nebula arc picker · Fleeting Fragments (<a href="https://raw.githubusercontent.com/whygugesooslim/Cijianji/dfd9fc293850716df20a936c769373297bc61c2f/Demos/river-finish.webp">River of Dreams ripples/glass demo</a>)</sub>
</p>

<details>
<summary>All six themes</summary>

<p align="center">
  <a href="Screenshots/showcase-themes.webp"><img src="Screenshots/showcase-themes.webp" width="96%" alt="Top row light skies: Daybreak Nebula, Clouds at Dawn & Dusk, River of Dreams. Bottom row dark skies: Starlight, Silent Milky Way, Fleeting Fragments"></a>
  <br>
  <sub>Top: Daybreak Nebula · Clouds at Dawn & Dusk · River of Dreams | Bottom: Starlight · Silent Milky Way · Fleeting Fragments</sub>
</p>

</details>

## Privacy, sync, and backups

Enabling **App Lock** encrypts the local journal database, search index, and media. Use a journal password or, on supported devices, set up biometric unlock or require both. You can still write while locked, with access only to what you write in that session. After you authenticate, the app merges finished drafts into their original day. If the day is already sealed, they go on an additional page.

App Lock and new encrypted `.diary` backups share a recovery key. Folder sync uses a separate sync recovery key. Each key is shown once when it’s generated. Save both and keep them separate from your backups. If you forget your journal password, you’ll need device authentication and the full App Lock recovery key.

<p align="center">
  <a href="Screenshots/showcase-privacy.webp"><img src="Screenshots/showcase-privacy.webp" width="96%" alt="Settings entry in theme picker, 1.15.0 Settings overview, and App Lock configuration"></a>
  <br>
  <sub>Settings entry · 1.15.0 Settings overview · App Lock options</sub>
</p>

### Sync your devices

On iPhone or iPad, open Settings → Folder Sync (设置 → 文件夹同步). On Mac, choose 此间 → 资料与同步… in the menu bar.

1. On the first device, choose Create Sync (创建同步). Select a dedicated empty folder in iCloud Drive or another service that can share files across your devices. Save and confirm the sync recovery key.
2. Once the folder reaches your other devices, choose Join Existing Sync (加入已有同步) on each one. Select the same folder and enter the sync recovery key. A folder stored only on one device cannot sync across devices.

The app encrypts entries, attachments, and deletion records before writing them to the folder. Each device keeps its own database and search index. Changes appear on another device once the file service delivers them and the app merges them. **Deletions sync too, so keep a separate backup.**

Passages written separately on the same day appear in the order they were started. If two devices edit the same passage offline, or one edits it while the other deletes it, the app compares the versions they started from. If the conflict can’t be resolved automatically, it sets that day aside for review. Other days continue syncing. To review the versions, choose 核对异稿 on iPhone or iPad, or 核对暂缓的日记 on Mac. With the folder available, you can choose 保留各稿 to keep each version.

**Upgrading from an older version.** The app can read existing entries and reuse folder permissions and sync progress. Permissions and progress from the earlier CloudKit system don’t carry over. Versions through 1.14.8 lack full per-passage edit and deletion history. Saving in an older version can also strip the marker that identifies an unsealed passage on an additional page. The app keeps those passages read-only if their status is unclear. Until all devices are updated, avoid editing or deleting the same passage on different devices at the same time.

### Back up and restore

An encrypted backup includes original and additional pages already in your local library and the media they reference. Incoming versions awaiting review stay in the original library and don’t prevent a backup. To include them, review and merge them first. A full backup must wait for any drafts written while locked to be merged and for pending recordings to be recovered or set aside.

A restore adds entries only for days that are missing locally or have only deletion records. If an entry differs, the app keeps your local copy and lists the date. You can also restore just the missing originals that pass verification. Older backups still need the key or password used to create them.

For reading, export plain text, text with original media, or a PDF. A PDF shows only the waveform and duration of a recording. The [Python reader](Tools/unpack_diary.py) can verify a backup offline or extract daily Markdown files, original media, and optional JSON for reading. **Keep the original `.diary` file and its credentials to restore your journal in the app.**

<details>
<summary>Read a backup offline on a computer</summary>

Use Python 3.9 or later with `cryptography`. These examples assume `journal.diary` is in the repository root. Enter the key or original password when prompted. Choose an output directory that does not yet exist. Extracted files are unencrypted.

```sh
python3 -m pip install cryptography
python3 Tools/unpack_diary.py journal.diary --verify
python3 Tools/unpack_diary.py journal.diary --output MyJournal --json
```

The last two commands work offline. On Windows, you can use `py` in place of `python3`. See the [backup format and extraction instructions](Tools/FORMAT.md).

</details>

## License

Original project **此间集 (Cijianji)** · Original repository [https://github.com/whygugesooslim/Cijianji](https://github.com/whygugesooslim/Cijianji)

The [Cijianji Non-Commercial License 1.0](LICENSE) permits non-commercial use and modification. Private, non-commercial changes for personal or internal use need not be published. When distributing the project, retain attribution, the full license, and the applicable notices. If you distribute a modified version, identify it as such, describe the main changes, and provide the corresponding complete source code free of charge under the same license. Commercial use requires prior written permission. You can contact the maintainer through [Issues](https://github.com/whygugesooslim/Cijianji/issues).

Section 5 covers theme artwork, icons, and overview images. The bundled fonts use the [SIL Open Font License 1.1](Diary/Resources/Font-Licenses.txt). See the [SQLCipher license](Diary/SQLCipher-LICENSE.txt) for its terms.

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
