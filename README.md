<p align="center">
  <img src="docs/converter.png" alt="Video Converter" width="80" height="80">
  &nbsp;
  <img src="docs/downloader.png" alt="Video Downloader" width="80" height="80">
</p>

<h1 align="center">Video Tools</h1>

<p align="center">
  <strong>Batch video conversion and downloads with FFmpeg and yt-dlp.</strong><br>
  Trim a batch of recordings, keep multiple audio tracks or save a playlist with subtitles.
</p>

<p align="center">
  <a href="README.md"><strong>English</strong></a> · <a href="README.ru.md">Русский</a><br>
  <a href="#features">Features</a> · <a href="#screenshots">Screenshots</a> ·
  <a href="#getting-started">Getting started</a> · <a href="#documentation">Documentation</a>
</p>

<p align="center">
  <img alt="Video Tools v22" src="https://img.shields.io/badge/Video_Tools-v22-6249e8">
  <img alt="Windows desktop apps" src="https://img.shields.io/badge/desktop-Windows-2878ce">
  <img alt="Bash for Linux, macOS and Windows" src="https://img.shields.io/badge/Bash-Linux_·_macOS_·_Windows-098577">
  <img alt="PowerShell and CMD" src="https://img.shields.io/badge/Windows_CLI-PowerShell_·_CMD-555">
</p>

[![Twelve timestamped frames from a zoom into the Mandelbrot set, exported by Video Converter](docs/screenshots/contact-sheet.png)](docs/screenshots/contact-sheet.png)

<p align="center">
  <em>One 24-second clip, 12 frames, one PNG.</em> <a href="#make-a-contact-sheet">Make a contact sheet</a>
</p>

**Video Converter** processes files on your computer. **Video Downloader** saves media from YouTube and other sites supported by yt-dlp. Use either tool on its own, or point the converter at your downloads folder to process an entire playlist in one pass.

The Windows apps have a **Russian interface**. The steps below include the labels you will see on screen. Bash scripts run on Linux, macOS and Windows with Git Bash.

## Features

### Video Converter

- **Process a folder or a selection.** Inspect the audio tracks in each recording, check the total size and keep the original subfolder layout. Preview the commands before encoding.
- **Cut one excerpt or split a long recording.** Enter start and end times from your player, split at regular intervals or move cuts to nearby pauses in speech.
- **Encode or copy streams.** Use H.264, HEVC, AV1 or VP9, with NVIDIA NVENC or Intel Quick Sync where available. Save encoding profiles in the Windows app. Stream copy skips re-encoding and filters.
- **Keep the tracks you need.** Preserve both the original and a dub, extract audio, normalize volume, burn subtitles into the picture or add a selectable subtitle track.
- **Review a recording at a glance.** Export individual PNG frames or a contact sheet with timestamps. You can also join compatible clips in path order.
- **Use your own server** for optional remote encoding or speaker-labelled transcription. Ordinary local conversion works offline.

### Video Downloader

- **Queue links.** Paste several URLs, pick a single video or a playlist and select a range of entries. A download archive lets you skip items you already have.
- **Choose what to save.** Select video up to 2160p where available, extract audio in MP3, M4A, Opus, FLAC or WAV, or download subtitles alone. Keep captions next to the video or embed them.
- **Control the download.** Save a time range, set a speed limit, use a proxy or cookies, and mark or remove SponsorBlock segments. Full recordings, clips and audio have distinct names and archive entries.
- **Add a translated voice track** using vot-cli-live and an external translation service. Keep two tracks, replace the original or preview a ten-second mix and adjust both volumes in the Windows app.
- **Follow channels from Bash.** Group channels by category, limit the date range and preview a batch before downloading it.

## Screenshots

The screenshots show the Windows apps running v22 with local demo files. Click an image for the full size or see the [gallery notes](docs/screenshots/README.md) to reproduce the examples.

| Video Converter · Four clips exported | Video Downloader · Three downloads completed |
| --- | --- |
| [![Completed H.264 batch with a five-second cut and both audio tracks selected](docs/screenshots/converter.png)](docs/screenshots/converter.png) | [![Three local videos in the completed queue with the yt-dlp log](docs/screenshots/downloader.png)](docs/screenshots/downloader.png) |
| **Batch selection · English and Russian audio** | **Video Downloader R · MP3 and playlist range** |
| [![Four of five files selected with both audio streams listed for the highlighted video](docs/screenshots/batch.png)](docs/screenshots/batch.png) | [![Rust app after MP3 extraction with playlist entries 2 through 6 queued](docs/screenshots/downloader-rust.png)](docs/screenshots/downloader-rust.png) |

## Getting started

Download and extract the repository ZIP or clone it with `git clone https://github.com/guru431/video-tools.git`. The repository includes both Windows apps. Install the external programs for the tool you want to use. Clone the repository to run tests or rebuild the applications.

| Windows app | What to put next to it |
| --- | --- |
| [Video Converter](ffmpeg/_VideoConverter_v22.exe) | Put [FFmpeg](https://ffmpeg.org/download.html) (`ffmpeg.exe`) in `ffmpeg/`. |
| [Video Downloader](yt-dlp/_VideoDownloader_v22.exe) | Put [yt-dlp.exe](https://github.com/yt-dlp/yt-dlp/releases) and `ffmpeg.exe` in `yt-dlp/`. Add [deno.exe](https://github.com/denoland/deno/releases) for YouTube. |
| Audio translation (optional) | Add [vot-cli-live.exe](https://github.com/FOSWLY/vot-cli) to `yt-dlp/`. Include `ffprobe.exe` for dual audio. |

The apps and scripts check their own folder first, then `PATH`. To share one FFmpeg installation, add its `bin` directory to `PATH`. On Windows, [FFmpeg builds](https://www.gyan.dev/ffmpeg/builds/) include both `ffmpeg.exe` and `ffprobe.exe`. On Linux and macOS, install the same tools through your package manager and run the Bash scripts below.

### Windows desktop

1. Open `_VideoConverter_v22.exe` or `_VideoDownloader_v22.exe`. Click **Проверить окружение** (Check environment) to see which tools the app found.
2. **To convert**, choose a source and a separate output folder. Use **Состав пакета…** (Batch contents) to inspect files, then **Только отмеченные** (Selected only) to limit the run. Click **Начать перекодирование** (Start conversion).
3. **To download**, paste a URL and press Enter, or use **Вставить список** (Paste list) for one link per line. Choose a folder and quality, then click **Начать загрузку** (Start download). Right-click a finished item to find the saved files.

The native Windows x64 [converter](ffmpeg/rust/README.md) and [downloader](yt-dlp/rust/README.md) in Rust read the same settings and run external tools. Build them locally with `python ffmpeg/rust/build.py` and `python yt-dlp/rust/build.py` using Python 3.11+ and Rust with Cargo. The converter uses `curl.exe` for service requests.

### Command line

Run the Bash commands for the tool you need from the repository root. The copy commands keep existing settings.

```bash
cp -n ffmpeg/config.ini.example ffmpeg/config.ini
cp -n yt-dlp/config.ini.example yt-dlp/config.ini

bash ffmpeg/FFmpeg_Converter_run_v22.sh --doctor
bash yt-dlp/Downloading_from_YouTube_v22.sh --doctor
```

**Convert a folder.** Set `source` and `destination` under `[folders]` in `ffmpeg/config.ini`. The template reads from `ffmpeg/_video_/0` and writes to `ffmpeg/_video_/1`. Set `dry_run = yes` under `[other]` to preview the commands, then switch it back to `no` to write the files.

```bash
bash ffmpeg/FFmpeg_Converter_run_v22.sh
```

**Preview a download.** Replace the sample URL with one you can download and remove `--dry-run` to save the video. The default destination is `yt-dlp/_video_/`.

```bash
bash yt-dlp/Downloading_from_YouTube_v22.sh --quality 1080 --no-playlist --dry-run "https://example.org/clip.mp4"
```

<details>
<summary>PowerShell and CMD entry points</summary>

```powershell
# PowerShell CLI
powershell -File ffmpeg\FFmpeg_Converter_run_v22.ps1 --doctor
powershell -File ffmpeg\FFmpeg_Converter_run_v22.ps1

# Windows forms from source
powershell -File ffmpeg\FFmpeg_Converter_run_win_v22.ps1
powershell -File yt-dlp\Downloading_from_YouTube_v22.ps1

# CMD
.\ffmpeg\FFmpeg_Converter_run_v22.cmd
.\yt-dlp\Downloading_from_YouTube_v22.cmd
```

The CMD downloader prompts for settings and ignores `config.ini`. The CMD converter supports basic local jobs. Use Bash, PowerShell or the Rust converter for silence detection, audio track selection, contact sheets, remote encoding and transcription. Only Bash supports `parallel_files` and channel batches.

</details>

## Examples

Edit existing keys in the relevant `config.ini`. The converter uses the first occurrence of a key. For options such as `codec = +libx264`, the leading `+` enables the setting and `-` disables it.

### Make a contact sheet

In **Video Converter**, select **Кадры** (Frames), choose **Лист из N кадров** (Contact sheet) and enter `12`. In Bash or PowerShell, use these settings in `ffmpeg/config.ini` and run the converter.

```ini
[options]
create_frame = yes
contact_sheet = 12
```

Each video produces a file such as `Coast_sheet.png`. Choose 2–36 frames and use an FFmpeg build with `drawtext`. For a separate PNG every 30 seconds, set `contact_sheet = 0` and `frame_interval = 30`.

### Cut a clip and keep both audio tracks

This example takes five seconds from each file, starting two seconds in. It matches the converter screenshot. Turn off **Кадры** or set `create_frame = no` and `contact_sheet = 0` if you tried the previous example.

```ini
[split]
start = +00-00-02
length = +00-00-05

[audio]
tracks = all
```

With `start` disabled, `length` splits the recording into successive parts. In the Windows app, choose **До** (Until) to enter an end time instead of a duration. For local encoding, `tracks` also accepts `auto` or a track number starting at 1.

### Download a clip with synchronized subtitles

1. Set `download_with_video = sidecar` under `[subtitles]` in `yt-dlp/config.ini` and download the complete video with captions. A direct download of a short clip leaves captions on the original timeline.
2. Keep the video and captions together, for example `lecture.mp4` and `lecture.vtt`. The converter also accepts SRT and a single language-tagged file such as `lecture.en.vtt`.
3. In `ffmpeg/config.ini`, set `subtitles = +meta` under `[video]` and choose the clip under `[split]`. Use `+burn` for captions permanently visible in the picture.

### Preview a channel batch

Copy [channels.txt.example](yt-dlp/channels.txt.example) to `yt-dlp/channels.txt`. Each active line is `category|handle|mode`. Omit the leading `@` from the handle. Choose `videos` or `playlists`. For example, `tech|SomeTechHandle|videos` puts the channel in the `tech` subfolder.

```bash
bash yt-dlp/Downloading_from_YouTube_v22.sh --batch --category tech --dry-run
```

Remove `--dry-run` to download the matching channels. Use `--batch` without a URL. For a single video already in the archive, `--redownload URL` bypasses the archive once and protects the existing file.

## Documentation

| Topic | Reference |
| --- | --- |
| Conversion and transcription | [Converter settings](ffmpeg/config.ini.example) · [Sample transcript](tests/fixtures/asr/basic.txt) · [Rust edition](ffmpeg/rust/README.md) |
| Downloads | [Downloader settings](yt-dlp/config.ini.example) · [Channels](yt-dlp/channels.txt.example) · [Rust edition](yt-dlp/rust/README.md) |
| How the tools work | [Platform differences and design decisions](docs/constraints.md) · [Build notes](tools/README.md) |
| Contributing | [Development](#development) · [Testing guide](tests/TESTING.md) · [Release manifest](release-manifest.json) |

The configuration templates and most technical references are in Russian. Expand a topic below for setup details in English.

<details>
<summary>Settings, output files and repeat runs</summary>

- The apps read defaults from the adjacent `config.ini`. Relative media paths start at the application or script folder. The downloader archive path is relative to the download folder. Keep working configurations, channel lists and credentials out of Git.
- The converter reads `[other] format_files_in` to select input extensions. In the Windows app, saved encoding profiles cover codecs, size, quality and sound. Folders, server settings, credentials, cuts and overwrite choices stay out of those profiles.
- For repeat runs, use a separate output folder. The converter skips a nested destination. If `source` and `destination` are the same folder, the next batch can include earlier outputs with matching extensions.
- For split jobs the converter prepares every part before replacing the previous set. Allow space on the destination drive for temporary files. With `overwrite_existing = no`, a conflicting part without a matching record stops processing for that input. A job can produce at most 1,000 parts per file.
- The converter uses `.ffconv` records to check completed outputs and clean up obsolete parts after a successful run. Windows stores them in `%LOCALAPPDATA%\FFmpegConverter\state`. Linux and macOS use `$XDG_STATE_HOME/ffmpeg-converter` or `~/.local/state/ffmpeg-converter`. Set `FFCONV_STATE_DIR` to an absolute path to override this. Existing records alongside media are recognized and can migrate on the next run. Check the directory and counters with `--doctor`.
- For WebM, try `libvpx-vp9` and `libopus`. For MP4, try `libx264` and `aac`. Set `[gpu] hw_accel` to `+nvidia`, `+intel` or `+off`. With `copy_codecs = yes`, filters and encoding options do not apply.

</details>

<details>
<summary>Download formats, networking and voice translation</summary>

- Use `--help` for all presets. `[download] format_preset = auto` selects a format by site. Choose `playlist = auto`, `single` or `full`, or pass `--no-playlist` or `--yes-playlist`. Use `audio_format` for audio-only downloads and `sponsorblock = off`, `mark` or `remove` for segment handling.
- In Bash and both downloader GUIs, `~/` in `base_dir`, `cookies.file` and `archive_file` refers to your home folder. For `audio_format = best` these versions use ffprobe to confirm that WebM files contain audio and no video before updating the archive.
- Under `[subtitles]` choose `download_with_video = off`, `sidecar` or `embed`. Use `--subs` for subtitles alone. Availability of manual and automatic captions depends on the source.
- Configure `[network] speed_profile` (`careful`, `normal` or `fast`), `limit_rate`, HTTP or SOCKS proxy and browser or file cookies in the local settings. The downloader's environment check reports free space in the temporary and destination folders.
- Audio translation requires a single full video and an external service. On Windows use `vot-cli-live.exe`. Choose `dual_track`, `replace` or `mix` in `[translation] mode` and `ru`, `en` or `kk` in `target_lang`. With `keep_original = true` the translated copy sits next to the original. Translation is unavailable for playlists, clips, audio-only downloads and SponsorBlock removal.
- **Privacy.** The translation tool sends the video URL to an external service. Version 22 disables TLS certificate verification for the translator process. Keep private links out of this mode.

</details>

<details>
<summary>Remote encoding</summary>

Set `[remote] enabled = yes` in `ffmpeg/config.ini` to use a compatible service for encoding and cuts. File discovery, names and completion records remain local. Stream copy, merging, frame export, audio-only conversion and audio extraction run locally.

Include the API version in `endpoint`, for example `https://transcode.example.com/v1`. Set `api_key` locally or use `${TRANSCODE_URL}` and `${TRANSCODE_API_KEY}` as the values. If set, `api_key_command` takes precedence and supplies the key during startup. The Windows form applies connection changes to the current session.

Run `bash ffmpeg/FFmpeg_Converter_run_v22.sh --remote-selftest` to upload a test clip, run a real job and verify the download on the configured service. A failed initial check stops the run. After that, `on_failure = abort` is the default. Explicit `on_failure = local` allows local retries, reports them in the summary and returns a nonzero exit status.

Without local FFmpeg, the client can use the server for duration and only check that the downloaded file is nonempty. Silence detection requires local FFmpeg.

</details>

<details>
<summary>Transcription with a WhisperX speech server</summary>

Set `[asr] enabled = yes` in `ffmpeg/config.ini`. This mode replaces conversion. Configure `endpoint`, `api_key` or `api_key_command`, and `pinned_pubkey` for a self-signed HTTPS service. The settings accept `${ASR_URL}` and `${ASR_API_KEY}`. If you list endpoints separated by spaces, the first one to respond is used.

Select a one-based `audio_track` and enable `diarize` for speaker labels. Local FFmpeg extracts mono 16 kHz FLAC and curl sends only the audio. Long recordings are split according to server limits. Speaker labels are independent between parts.

The destination mirrors the input tree with `name.txt` and `name.asr.json`. With overwrite disabled, a complete pair is skipped and an incomplete pair is reported before upload. Restore a missing text file locally with `bash ffmpeg/FFmpeg_Converter_run_v22.sh --asr-restore name.asr.json`. An existing transcript is preserved.

</details>

## Development

Before committing, run `bash scripts/bootstrap-public-repo.sh` or `scripts\bootstrap-public-repo.cmd` on Windows. This enables the [pre-commit hook](.githooks/pre-commit) and initializes the local denylist from [the example](.sanitize-patterns.example). Keep `.sanitize-patterns` private. [CI](.github/workflows/ci.yml) runs platform checks, scans for secrets and verifies the Windows release.

```bash
bash tests/run_tests.sh --fast
bash tests/run_tests.sh
```

<details>
<summary>Build the Windows apps and verify a release</summary>

For a release, commit the source changes first and start with a clean working tree.

```powershell
powershell -File tools\check_release.ps1
powershell -File tools\check_release.ps1 -Verify
```

The first command runs the tests with `STRICT_SKIP=1`, builds both WinForms apps using a pinned copy of ps2exe and writes the manifest. Use `-Verify` on its own to check existing artifacts. See the [build guide](tools/README.md#check_releaseps1) for individual builds and [icon generation](tools/README.md#make_iconsps1). Each optional Rust build has its own manifest.

</details>

<details>
<summary>Repository layout and test file index</summary>

```text
ffmpeg/
├── config.ini.example                  # Local settings template
├── FFmpeg_Converter_run_v22.*          # Bash, PowerShell and CMD launchers
├── FFmpeg_Converter_run_win_v22.ps1    # Windows GUI
├── FFmpeg_Converter_script.*           # Conversion and file handling
├── remote_client.* and asr_client.*    # Optional service clients
├── rust/                               # Windows x64 converter
└── state_paths.* and subtitle_window.ps1
yt-dlp/
├── config.ini.example and channels.txt.example
├── Downloading_from_YouTube_v22.*      # Bash, CMD and Windows GUI
└── rust/                               # Optional Windows x64 app
tests/
├── ffmpeg/                             # 31 test files
├── yt-dlp/                             # 17 test files
└── common/                             # 12 files
```

The converter launchers read `config.ini` and pass enabled and disabled values to the worker as `:+:value` and `:-:value`. The downloader keeps its command construction in each entry point. The Bash test runner uses mock programs and reports the totals for your platform.

```bash
bash tests/run_tests.sh ffmpeg   # 31 files
bash tests/run_tests.sh yt-dlp   # 17 files
bash tests/run_tests.sh common   # 12 files
```

### FFmpeg tests (31 files)

| File | Coverage |
| --- | --- |
| `test_01_config_sh` | Bash configuration and case-sensitive variable expansion |
| `test_02_config_ps1` | PowerShell configuration |
| `test_03_audio_args` | Audio encoder arguments |
| `test_04_video_args` | Video encoder and container arguments |
| `test_05_filters` | Scaling, rotation, speed and progress timestamps |
| `test_06_gpu` | NVENC, Quick Sync and CPU fallback |
| `test_07_integration` | Bash integration with MP4 input and mock tools |
| `test_08_ps1_audio_video` | PowerShell audio and video arguments |
| `test_09_ps1_filters_gpu` | PowerShell filters and GPU options |
| `test_10_cmd` | CMD converter arguments |
| `test_11_cmd_smoke` | CMD smoke test |
| `test_12_cmd_run_parser` | CMD launcher configuration, help and invalid flags |
| `test_13_parser_parity` | Quotes, comments and incomplete lines across parsers |
| `test_14_audio_only_codec` | Codec and container for audio-only output |
| `test_15_findings` | Replacements, old parts, collisions, merge order and silence detection |
| `test_16_gui_state` | Success, failure and cancellation in the Windows app |
| `test_17_literal_paths` | Literal PowerShell paths with square brackets |
| `test_18_findings_audit` | Dry runs, in-place merge protection and final renames |
| `test_19_findings_paths` | Input discovery, destination paths and split names |
| `test_20_remote_map` | Mapping settings to server operations |
| `test_21_remote_client` | HTTP checks, chunked uploads, job tracking and cancellation |
| `test_22_remote_ps1` | PowerShell uploads and test clip generation |
| `test_23_remote_parity` | Identical request JSON in Bash and PowerShell |
| `test_24_gui_worker_runspace` | Worker execution inside the GUI runspace |
| `test_25_asr_client` | Bash speech client, limits, chunks and transcripts |
| `test_26_asr_ps1` | PowerShell speech client, curl and cancellation |
| `test_27_asr_parity` | Identical transcription plans, arguments and text |
| `test_28_asr_integration` | Bash transcription and interrupted output writes |
| `test_29_asr_ps1_integration` | PowerShell transcription, GUI cancellation and CLI exit codes |
| `test_30_rust` | Rust converter, FFmpeg commands, manifests, service requests and transcripts |
| `test_31_state_parity` | Shared manifests and repeated in-place runs |

### yt-dlp tests (17 files)

| File | Coverage |
| --- | --- |
| `test_01_read_config` | Downloader configuration |
| `test_02_format_args` | Format presets and quality choices |
| `test_03_cookie_args` | Browser and file cookies |
| `test_04_integration` | Bash downloads with a mock yt-dlp |
| `test_05_cmd` | Interactive CMD downloader |
| `test_06_ps1` | PowerShell downloader |
| `test_07_new_features` | Audio formats, SponsorBlock and captions |
| `test_08_findings` | Downloader regression cases |
| `test_09_speed_profile` | Network profiles across Bash and PowerShell |
| `test_10_archive_skip_parity` | Archive skips, batch input and exit code 101 |
| `test_11_findings_f4_f15` | Translation failures, naming, URL checks and trim times |
| `test_12_findings_cli` | Playlist flags, cookie options and translation checks |
| `test_13_path_limit` | Windows path length limits across launchers |
| `test_14_stop_and_window` | Stopping child processes and minimizing the window |
| `test_15_cmd_smoke` | CMD menus, arguments and exit codes |
| `test_16_rust` | Rust queue, settings, tool discovery, downloads and translation |
| `test_17_parser_parity` | Shared INI fixture for Bash, PowerShell and Rust |

### Common tests (12 files)

| File | Coverage |
| --- | --- |
| `test_framework_selfcheck` | Assertion handling under `pipefail` and literal matches |
| `test_encoding` | Encoding, BOM and line endings |
| `test_config_keys` | Configuration keys across platforms |
| `test_config_contract` | Configuration key contract |
| `test_guardrails` | Static regression checks and README test indexes |
| `test_path_matrix` | Quoting and special characters in Windows paths |
| `test_ytdlp_preset_parity` | Download preset parity |
| `test_build_strip` | Build-time comment removal and checksum format |
| `test_mocks_contract` | FFmpeg mock formats, frames and encoder listing |
| `test_pre_commit_hook` | Pre-commit checks in a temporary repository |
| `test_privacy_scan` | Privacy checks, filenames and binary exclusions |
| `test_docs_links` | Documentation links, executable paths and manifests |

</details>

## Contributors

[Codex](https://github.com/codex) and [Claude](https://github.com/claude) assist with this project.
