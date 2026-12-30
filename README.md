# ClipTimbre for DaVinci Resolve

A DaVinci Resolve Studio panel for cutting streams into clips and highlights, shortening pauses and finding a selected voice. Audio processing runs locally.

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

Choose **Settings → Interface language / Язык → Русский** for Russian, or **Настройки → Язык интерфейса → English** to switch back. The choice applies immediately and persists across profiles. The transcription language is independent.

### Automatic editing

Open the source timeline, unlock the tracks and enable **Auto Track Selector**. On **Auto edit**, choose an output and click **Create timeline** or **Create timelines**. ClipTimbre runs the required checks and builds editable copies with separate tracks. The source timeline, its markers and previous reports stay intact. Export files separately in Resolve.

| Mode | Output | Settings |
| --- | --- | --- |
| **Full video** | The whole recording with shorter pauses | By default, shorten quiet stretches of at least 1500 ms to about 300 ms. Lower the silence level from −42 to −50 dBFS if soft speech gets cut. |
| **Short clips** | One timeline per moment | Set the maximum count, length and lead-in. Try six 30-second clips with 15 seconds before each reaction. |
| **Highlights reel** | One compilation in source order | Use the same controls as for short clips. For a reel of up to about three minutes, try twelve 15-second clips with a five-second lead-in. |
| **YouTube** | One editable timeline per full watch with commentary | Minimum duration, time before and after each watch, and maximum video count. |
| **Selected voice** | Sections with the chosen speaker | Use **Choose voice…** to select a profile or set a temporary sample. Choose how much context to keep before and after each match. Overlaps merge. |

**Full video** uses the mix level by default. Over continuous game audio or music, enable **Detect gaps in speech** to shorten sections without any detected speaker. This can cut action without dialogue. To preserve motion, enable **Only shorten pauses when the picture is still** and check **Track & area…**. An entirely quiet mix in level mode or no detected speech in speech mode produces no copy.

#### Clips with context

In **Auto edit → Short clips** or **Highlights reel**, set the count, length and preferred lead-in. Leave the search box empty for automatic selection. **Mixed** is the default and looks for conversations, questions with answers, stories, laughter and audio peaks. Word timings and pauses help keep the setup and ending within the length limit. Overlapping picks and repeated passages are skipped. With a timeline audio map, clips stop at holes, file changes and source jumps of 30 seconds or more. A rendered mix lacks those edit boundaries.

- **Stories and dialogue** includes quiet speech. **Reactions** looks for audio peaks with surrounding dialogue. **Video replays** adds repeat candidates from the selected video track. Choose **Fast** to skip transcription and search.
- **Video + my reply** requires a sample on **Voice**. It looks for a different voice followed by the chosen one. This can surface an answer to a YouTube video or a guest. The plugin cannot identify the website or interpret the picture. Overlapping voices can cause missed or false matches.
- **Topic** looks for similar meanings, such as “choosing parts for a computer”. **Exact phrase** matches consecutive transcript words ignoring case, punctuation and the Russian ё/е distinction. A query filters the selected mode and stays out of profile defaults. The first topic search downloads the multilingual MiniLM model and tokenizer (about 127 MB). Transcription and search run locally. With caching enabled, unchanged transcript chunks can be reused.
- **Find clips** opens a list before editing. Select a row to read it, **Go to** its start or **Preview** the full proposed clip from source media without Resolve effects. **Exclude** removes it from the selection. **Back → Results** returns to the list while the panel stays open. For immediate editing, click **Create timelines** or **Create timeline** directly.

Transcription, speaker changes and story boundaries are estimates. Check both ends before export. Try a 45–60 second limit if a story keeps getting cut short.

**Save defaults** stores the mode and cut settings for the active profile. Set **In/Out only** per timeline. Full video preserves everything outside the range. Other modes keep only matches within the range. After audio export you can close the panel. Reopen it on the original timeline and profile to build the edit automatically. **Pause**, **Resume** and **Cancel scan** are available during analysis.

#### Whole YouTube videos with commentary

In **Auto edit → YouTube**, select the recorded stream track. Keep the whole frame for full-screen video or draw around a smaller player including its controls. Click **Find watches**. Defaults keep up to 30 watches lasting at least 30 seconds with up to 3 seconds before and 8 seconds after playback. There is no upper duration limit. Pauses and commentary stay in the edit. **Only my voice** requires a voice sample match during the watch.

1. Select a row. **To start**, **To end** and **Next event** seek on the original timeline. Cycle through player pauses and changes in expression with **Next event**.
2. Move the playhead to the desired first or last frame and click **Set start** or **Set end**. Both frames are included. Keep the selection inside the scan range and clear of neighbouring watches.
3. Check **Timeline name** for each row. Edit the suggested title or clear it for a numbered name such as **ClipTimbre YouTube 01** with a timestamp. Exclude unwanted rows and click **Create timelines**. The new timelines appear in the Media Pool. Export and upload separately.

Whole watches and individual **YouTube reactions** clips use the title visible in the recording. ClipTimbre compares several frames, so hidden, cropped or unclear titles may leave the field blank. Check spelling, especially names. Direct creation uses the same suggestions without review. Resolve reserves some characters, so a slash becomes **／**, for example. Repeated names get **(2)**, **(3)** and so on. Existing timelines keep their names.

On first use the plugin downloads the [Cyrillic and Latin text recognition model](https://huggingface.co/PaddlePaddle/cyrillic_PP-OCRv5_mobile_rec_onnx) (about 8 MB). Recognition runs locally without a YouTube account. The optional video cache stores recognized titles and timing information. If the model is unavailable, editing still works with numbered names.

Boundaries are estimates from motion, player controls, seek position and visual comparisons of titles. Hidden controls, seeks or long app switches may merge videos or split a watch. Leave room at both ends of a test range. A video that continues beyond the scan will be incomplete.

#### Webcam expressions and event order

**Webcam…** is available for whole watches and in **Reactions** and **YouTube reactions** for short clips and reels. On a recorded source frame draw around the streamer's face only, then click **Use webcam**. This selection applies to the selected track in the current panel. Use **Webcam… → Disable webcam** to clear it. Leave it off for an avatar. The plugin does not access a live camera.

The detector compares visible expression changes to the preceding seconds. A smile or surprised look can suggest a silent reaction. These are estimates of visible cues and cannot establish how someone feels. Short YouTube clips link the preceding scene change, player pause, speech, possible laughter and expression changes by time. Review the event sequence to check the connection. The voice filter still requires a voice match.

The first webcam scan downloads [YuNet](https://huggingface.co/opencv/face_detection_yunet) and [Progressive Teacher](https://huggingface.co/opencv/facial_expression_recognition) models, about 5 MB combined. Processing runs locally. The webcam cache contains event times, labels, strengths and a frame count. It does not store face images.

#### YouTube reactions

Open **Auto edit → Short clips** or **Highlights reel** and choose **YouTube reactions**.

1. Use the full frame for full-screen playback. For a smaller player, select the correct video track and draw a box around the player including the controls and seek bar. Mask chat and webcam overlays if needed. Try a short In/Out range first.
2. By default the plugin looks for speech or laughter after visible playback pauses. **Only my voice** requires a matching sample from **Voice** and also looks for replies to scene changes while playback continues. A similar voice in the video or a reply to chat can cause false matches.
3. Leave the query blank for automatic selection. **On screen** compares the image at each event with descriptions such as “chocolate egg” or “toy in someone's hand”. The object need not be mentioned aloud. **Topic** and **Exact phrase** search speech.
4. Click **Find clips** to see the trigger, estimated scene and transcript. **Go to reaction** seeks to the event on the source timeline. **Preview** plays the proposed clip including its setup. Exclude unwanted rows before building, or start editing directly from the settings page.

ClipTimbre samples motion and controls twice per second, compares selected frames using CLIP and matches them to audio on the edited timeline. Hidden controls, unusual themes, very short shots, similar players and Resolve effects may affect detection. The image alone cannot confirm which site is open. The first visual scan downloads CLIP weights (about 156 MB). The first **On screen** query downloads a multilingual model (about 139 MB). Frames, queries and audio are processed locally. When enabled, the video cache stores event times, categories and numerical frame descriptors.

### Analysis with manual review

Start with **Analyze → Check sources**. Double-click an issue to locate missing video on the selected track or audio that needs a render. Select checks and click **Run selected**. The queue can process video alongside audio. Voice and Whisper run in sequence to limit memory use. Voice requires a saved or temporary sample. **Analyze → Short voice pauses** requires Voice in the same run or compatible results from this timeline. To scan without a voice sample, open **Pauses**. Wait for any required Resolve audio export. The scan makes no cuts.

After audio export, you can close the panel and let the scan run in the background. Reopen ClipTimbre on the original timeline with the same voice profile to check progress and apply results. If the edit changed, ClipTimbre waits for the original layout.

**Pause** keeps completed checks and transcript chunks of up to three minutes each. **Resume** continues from the last checkpoint. The unfinished chunk or other unfinished check runs again. **Cancel scan** and **Discard** remove the current scan's temporary results.

**Save preset** stores checks, track, masks, transcription and pause settings for the current voice profile. Switching profiles restores the checks and areas. **Load preset** also applies the stored settings while preserving a feedback-calibrated threshold.
In Voice and Pauses, the strip above the list shows where markers fall on the timeline. Double-click a row to jump to the start of a region. Click **Refresh** after editing markers manually.

1. **Voice.** Select a voice profile or create one under **Manage profiles**. Position the playhead over clear speech. Click **Add sample** to save it to the active profile or **Set temporary reference** to use it on the current timeline. **Find voice** marks matches, including short speech windows. With at least four samples and a consistent majority, atypical recordings have less influence on the profile. The **Similarity** column shows how closely each match resembles the reference. **Correct match** and **Wrong match** calibrate the profile threshold using the match at the playhead.
2. **Pauses.** Choose a mode under **Find** and click **Mark pauses**. The scan follows trims and cuts in the current edit. When reading source clips directly, it skips empty space between clips.

   - **No speech** finds gaps in dialogue, even over music or game audio. No voice sample is required.
   - **Silence** looks for quiet audio across the whole mix. Start at −42 dBFS. Try −50 dBFS if soft speech gets marked.
   - **Selected voice gaps** runs a fresh voice search and marks breaks between matches. A proposed cut containing other detected speech stays for review.
   - **Short voice pauses** uses the original short-pause settings. Both speaker-specific modes need a sample in **Voice**.

   In the first three modes, **Minimum (ms)** sets the shortest gap to mark. There is no upper limit on gap length. Try **2000** with **Leave (ms)** set to **300** to shorten gaps of at least two seconds to about 0.3 seconds. Purple markers indicate eligible cuts. Red **Review** markers are for manual review only. Use **Preview** to listen, then **Tighten on copy** to shorten eligible marked gaps on a duplicate timeline after confirmation.

3. **Still picture.** Green markers indicate a still picture, even when someone is speaking. In **Pauses**, choose the video track and select **Mark still frames**. In supported file-backed clips, the scan marks still intervals of at least 1.2 seconds with motion before and after the hold. Choose **Select area…**, drag a box on the source frame, then click **Use area**. Drag inside the box to move it or drag its edges to resize it. **Full frame** resets the box. If the playhead is outside supported footage, a sample from the nearest supported clip appears. The box applies to all supported clips on that track. Switch to **Exclude zones**, draw up to eight boxes over overlays, or select a box and click **Remove**. Save a preset to reuse the areas. It only affects detection. Enable **Ignore corners** to mask all four corners of that area when a webcam overlay keeps moving. The paired markers are candidates for review.
4. **YouTube Safety.** Scan the current timeline with local Whisper transcription. Select a flagged phrase to read its context. **Rebuild markers** reapplies the saved scan without transcribing again. Reconstructed words (including split or stretched spellings), uncertain transcriptions and clusters of repeated profanity are marked for manual review and excluded from automatic censoring. **Edit risk rules** opens the local dictionary, which you can customize.
5. **Auto Censor.** Choose **Beep**, **Smooth Mute** or **Timeline Mute** to create a processed timeline copy from eligible findings. Timeline Mute keeps separate tracks and adds fades when audio can be mapped to the source. Keep the generated WAV files while the project references them.

### Analysis and editing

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
- Select a speech pause in **Pauses** or open **Review stills**. **Preview** opens a local MP4 with three seconds of context on each side in ffplay or the system player. For holds over 25 seconds it shows both edges. It uses selected track footage and accessible source audio without Resolve effects. Missing sources can result in black or silent sections. Previews older than an hour are removed on the next preview.

**Settings → Diagnostics → Open data folder** opens the settings and reports. Set `"audio_source_mode": "render"` in `config.json` to analyze the processed Resolve mix.

Open **About & updates** in the top-right corner of the panel. **Check for updates** compares your installed version with the latest stable GitHub release. The panel remembers the result and shows **Update available** in the header when it finds a newer version. **Open release** opens downloads and installation instructions. **Project links** contains shortcuts to GitHub and Telegram.

Previous interface · [Main window](docs/screenshots/dashboard.png) · [Settings](docs/screenshots/settings.png)

## Development and releases

`backend/` contains audio processing, `resolve_lua/` contains the panel and timeline integration, and `install.py` manages installation. Run `python -m unittest discover -s tests` for installer tests.

GitHub Actions checks pull requests and pushes to `main`. For a new release, update `VERSION`, commit the change, then tag and push the matching version as `vX.Y.Z`. After the checks pass, GitHub publishes the release with notes generated from the commit history and links to the source downloads.

## License

[AGPLv3](LICENSE) · [DaVinci Resolve interoperability permission](LICENSE-RESOLVE-EXCEPTION.md) · [Tabler Icons (MIT)](resolve_lua/icons/LICENSE)
