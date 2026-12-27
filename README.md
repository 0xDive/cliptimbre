# ClipTimbre for DaVinci Resolve

A DaVinci Resolve Studio panel for finding a selected voice, shortening pauses and reviewing dialogue before export. Audio processing runs locally.

[Русский](README.ru.md) · [GitHub](https://github.com/0xDive/cliptimbre) · [Releases](https://github.com/0xDive/cliptimbre/releases) · [Telegram](https://t.me/dev_dive)

## Install and uninstall

Install **DaVinci Resolve Studio 21** and **Python 3.12** (**3.11** on Intel Macs). On Windows on Arm, use x64 Python. Close Resolve before installing or uninstalling.

For a tagged version, follow the instructions on its release page. To use this checkout, run the matching command from this directory.

| Platform | Install | Uninstall |
| --- | --- | --- |
| macOS | `bash ./install_macos.sh` | `bash ./uninstall_macos.sh` |
| Windows | `.\install_windows.cmd` | `.\uninstall_windows.cmd` |
| Linux | `bash ./install_linux.sh` | `bash ./uninstall_linux.sh` |

Start Resolve and open **Workspace → Scripts → ClipTimbre**. The first install downloads Python packages. Speaker recognition and transcription download model weights on first use.

Installation preserves existing settings and voice profiles. Uninstall removes the menu item and keeps local data and the Python runtime. Fresh Windows and Linux installs use CPU PyTorch wheels by default. Pass `--pytorch-index URL` to install a compatible GPU build. Fresh Apple Silicon installs include MLX Whisper.

On Linux, use `zenity` for dialogs. Editing uses the Resolve API and requires no Accessibility permissions, Full Disk Access or keyboard automation. The panel was tested in Resolve Studio 21.0.4 on macOS. On Windows, we tested video pause detection, area selection and exclusion zones in Resolve Studio 21.1.1. Linux still needs testing in Resolve. [Studio feature matrix](https://documents.blackmagicdesign.com/SupportNotes/DaVinci_Resolve_Studio_21_Features.pdf)

## Use

Start with **Analyze → Check sources**. Double-click an issue to locate missing video on the selected track or audio that needs a render. Select checks and click **Run selected**. The queue can process video alongside audio. Voice and Whisper run in sequence to limit memory use. Voice requires a saved or temporary sample. Speech pauses require Voice in the same run or compatible results from this timeline. Wait for any required Resolve audio export. The scan makes no cuts.

After audio export, you can close the panel and let the scan run in the background. Reopen ClipTimbre on the original timeline with the same voice profile to check progress and apply results. If the edit changed, ClipTimbre waits for the original layout.

**Pause** keeps completed checks and transcript chunks of up to three minutes each. **Resume** continues from the last checkpoint. The unfinished chunk or other unfinished check runs again. **Cancel scan** and **Discard** remove the current scan's temporary results.

**Save preset** stores checks, track, masks, transcription and pause settings for the current voice profile. Switching profiles restores the checks and areas. **Load preset** also applies the stored settings while preserving a feedback-calibrated threshold.
In Voice and Pauses, the strip above the list shows where markers fall on the timeline. Double-click a row to jump to the start of a region. Click **Refresh** after editing markers manually.

1. **Voice.** Select a voice profile or create one under **Manage profiles**. Position the playhead over clear speech. Click **Add sample** to save it to the active profile or **Set temporary reference** to use it on the current timeline. **Find voice** marks matches, including short speech windows. With at least four samples and a consistent majority, atypical recordings have less influence on the profile. The **Similarity** column shows how closely each match resembles the reference. **Correct match** and **Wrong match** calibrate the profile threshold using the match at the playhead.
2. **Pauses.** After finding matches, click **Mark pauses**. **Proposed cut** shows how much time **Tighten short pauses** would remove. Rows marked **Review** appear in beige on the strip and require manual review. Tightening creates a new timeline and leaves the original edit and markers intact.
3. **Video playback.** In **Pauses**, choose the video track and select **Mark video pauses**. In supported file-backed clips, the scan marks still intervals of at least 1.2 seconds with motion before and after the hold. Choose **Select area…**, drag a box on the source frame, then click **Use area**. Drag inside the box to move it or drag its edges to resize it. **Full frame** resets the box. If the playhead is outside supported footage, a sample from the nearest supported clip appears. The box applies to all supported clips on that track. Switch to **Exclude zones**, draw up to eight boxes over overlays, or select a box and click **Remove**. Save a preset to reuse the areas. It only affects detection. Enable **Ignore corners** to mask all four corners of that area when a webcam overlay keeps moving. The paired markers are candidates for review.
4. **YouTube Safety.** Scan the current timeline with local Whisper transcription. Select a flagged phrase to read its context. **Rebuild markers** reapplies the saved scan without transcribing again. Reconstructed words (including split or stretched spellings), uncertain transcriptions and clusters of repeated profanity are marked for manual review and excluded from automatic censoring. **Edit risk rules** opens the local dictionary, which you can customize.
5. **Auto Censor.** Choose **Beep**, **Smooth Mute** or **Timeline Mute** to create a processed timeline copy from eligible findings. Timeline Mute keeps separate tracks and adds fades when audio can be mapped to the source. Keep the generated WAV files while the project references them.

### Analysis and editing in 0.18.4

- **Analyze → In/Out only** scans the marked interval. Audio and video marks must agree if both are set. Results appear in **Moments** at timeline times, preserving full-scan markers and reports. Speech pauses include a new voice scan. A temporary reference outside the selection may require a full mix export.
- **All voice profiles** runs Voice and scores other saved profiles against the same windows. Supply an active voice reference first. **Moments → Speakers** shows named matches, which may overlap. Voice markers and speech pauses use the active profile.
- **Technical checks** flags possible black frames lasting 0.5 seconds, stills lasting five seconds, near silence lasting three seconds, repeated peaks and sudden level increases. It needs accessible video and audio. Review these estimates manually. They use source video before Resolve effects and a mono 16 kHz audio signal.
- **Smart Cut** finds at least two seconds of quiet inside a confirmed video pause and retains 250 ms on either side. Selecting Voice also protects detected speech. Review **Moments → Smart Cut** before using **Apply Smart Cut** to remove all suggestions.
- **Moments → Build highlights** keeps the suggested Highlights with context in timeline order, merging overlaps. With In/Out, only highlights from the range are kept.
- After **Transcript & safety**, open **Moments → Transcript** or search for a phrase. Select a row and click **Toggle cut**. Repeat, then choose **Cut marked**. A new search resets the selection. **Export SRT + VTT** writes both files and opens the data folder. Range transcripts are available until the panel closes or another transcription completes. Subtitle times start at timeline zero.
- Text edits, Smart Cut, highlights and pause tightening ask for confirmation and work on a duplicate. **Tracks stay separate and editable.** Temporary clips on an extra video track define the ranges for Ripple Delete. The plugin removes that track afterwards. Review Fusion animations and transitions at cuts as you would after a manual ripple edit.
- Unlock tracks and enable Auto Track Selector. The plugin stops if clip positions or offsets differ from the plan. Older 0.18.1 edits still depend on their `[Source]` timelines. Run the edit again on the original timeline to get separate tracks.

The summary measures active queue time, excluding pauses, Resolve export and marker placement. **4×** means four seconds of footage processed per second. Audio checks share temporary decoded sound. Video pauses and replays share a single decode when selected together.

**Settings → Diagnostics → Measure** shows cache sizes. Choose Voice, Whisper, Video or All and click **Clear selected**. The cache includes speaker features, transcript chunks and video results with small replay frames. Clearing it preserves models, profiles and latest reports. Set `"cache_enabled": false` in `config.json` to disable persistent analysis caching. After an edit, matching voice windows, identical Whisper audio chunks including overlap and unchanged video ranges with matching settings can be reused. Edits near boundaries or changes to the mix can cause recomputation.

### Search and preview

- In **Moments**, type a phrase and press Enter to search the latest **Transcript & safety** or **YouTube Safety** transcript. New reports use word times. Older reports jump to the beginning of a segment.
- **Replays** matches moving sequences of at least three seconds. **Reactions** flags possible shouts and laughter using volume and rhythm. Music and effects can trigger false matches. **Highlights** ranks up to 30 suggestions with context from reactions and any replays found. **More like this** and **Less like this** adjust future rankings for that profile. Suggestions last for the current panel session.
- Select a speech pause in **Pauses** or open **Review video pauses**. **Preview** opens a local MP4 with three seconds of context on each side in ffplay or the system player. For holds over 25 seconds it shows both edges. It uses selected track footage and accessible source audio without Resolve effects. Missing sources can result in black or silent sections. Previews older than an hour are removed on the next preview.

**Settings → Diagnostics → Open data folder** opens the settings and reports. Set `"audio_source_mode": "render"` in `config.json` to analyze the processed Resolve mix.

Open **About & updates** in the top-right corner of the panel. **Check for updates** compares your installed version with the latest stable GitHub release. The panel remembers the result and shows **Update available** in the header when it finds a newer version. **Open release** opens downloads and installation instructions. **Project links** contains shortcuts to GitHub and Telegram.

Previous interface · [Main window](docs/screenshots/dashboard.png) · [Settings](docs/screenshots/settings.png)

## Development and releases

`backend/` contains audio processing, `resolve_lua/` contains the panel and timeline integration, and `install.py` manages installation. Run `python -m unittest discover -s tests` for installer tests.

GitHub Actions checks pull requests and pushes to `main`. For a new release, update `VERSION`, commit the change, then tag and push the matching version as `vX.Y.Z`. After the checks pass, GitHub publishes the release with notes generated from the commit history and links to the source downloads.

## License

[AGPLv3](LICENSE) · [DaVinci Resolve interoperability permission](LICENSE-RESOLVE-EXCEPTION.md) · [Tabler Icons (MIT)](resolve_lua/icons/LICENSE)
