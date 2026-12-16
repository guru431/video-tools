use crate::{bundle::*, config::*};
use anyhow::Result;
use regex_lite::{Captures, Regex};
use std::{
    fs,
    path::{Path, PathBuf},
};

fn limit(base: &Path, template: &str) -> (String, bool) {
    // Leave room for .part, format ids and fragment suffixes on Windows.
    let fields = Regex::new(r"%\(([^)]*)\)([^a-zA-Z%]*)([a-zA-Z])").unwrap();
    let mut used = base.as_os_str().to_string_lossy().encode_utf16().count()
        + 1
        + 32
        + fields.replace_all(template, "").encode_utf16().count();
    let mut caps = [0usize; 3];
    let group = |name: &str| match name.split(['|', ',', '.']).next().unwrap() {
        "title" => Some(0),
        "playlist" => Some(1),
        "uploader" | "channel" => Some(2),
        _ => None,
    };
    for m in fields.captures_iter(template) {
        let max = m[2].strip_prefix('.').and_then(|v| v.parse::<usize>().ok());
        if let Some(i) = group(&m[1]) {
            let cap = if caps[i] == 0 {
                [100, 45, 30][i]
            } else {
                caps[i]
            };
            caps[i] = cap.min(max.unwrap_or(cap));
        } else {
            used = used.saturating_add(max.unwrap_or_else(|| {
                match m[1].split(['|', ',', '.']).next().unwrap() {
                    "ext" => 5,
                    "playlist_index" | "autonumber" => 4,
                    "upload_date" | "release_date" => 8,
                    "id" => 12,
                    _ => 30,
                }
            }));
        }
    }
    let mut missing = used
        .saturating_add(caps.iter().sum::<usize>())
        .saturating_sub(259);
    for (cap, min) in caps.iter_mut().zip([25, 15, 10]) {
        let cut = cap.saturating_sub(min).min(missing);
        *cap -= cut;
        missing -= cut;
    }
    let result = fields.replace_all(template, |m: &Captures| {
        if let Some(i) = group(&m[1])
            && (m[2].is_empty() || m[2].starts_with('.'))
            && caps[i] > 0
        {
            format!("%({}).{}{}", &m[1], caps[i], &m[3])
        } else {
            m[0].to_owned()
        }
    });
    (result.into_owned(), missing > 0)
}

#[test]
fn alternative_fields_share_the_path_budget() {
    let base = "a".repeat(116);
    let (t, w) = limit(
        Path::new(&base),
        r"%(uploader,channel)s\%(title|Без имени)s.%(ext)s",
    );
    assert_eq!(t, r"%(uploader,channel).30s\%(title|Без имени).73s.%(ext)s");
    assert!(!w);
    let (t, w) = limit(Path::new(&"a".repeat(218)), "%(title).20U.%(ext)s");
    assert_eq!(t, "%(title).20U.%(ext)s");
    assert!(w);
}

pub struct Plan {
    pub args: Vec<String>,
    pub warnings: Vec<String>,
    pub long_path: bool,
    pub archive: Option<PathBuf>,
    pub translate: bool,
    pub media: PathBuf,
    pub subtitles: PathBuf,
    pub audio: PathBuf,
    pub staged: PathBuf,
}

impl Plan {
    pub fn new(tools: &Tools, s: &Settings, item: &Item, retry: bool, temp: &Path) -> Result<Self> {
        let mut warnings = Vec::new();
        let mut args = Vec::<String>::new();
        macro_rules! add{($($arg:expr),+ $(,)?)=>{{$(args.push(($arg).to_string());)+}}}
        let (frags, retries, sock) = [(4, 10, 30), (1, 20, 60), (8, 5, 15)][s.speed];
        add!(
            "-c",
            if s.continue_on_error {
                "--no-abort-on-error"
            } else {
                "--abort-on-error"
            },
            "-w",
            "--windows-filenames",
            "--compat-options",
            "filename-sanitization",
            "--retries",
            retries,
            "--fragment-retries",
            retries,
            "--file-access-retries",
            5,
            "--socket-timeout",
            sock,
            "--concurrent-fragments",
            frags,
            // The Windows standalone tool can ignore PYTHONIOENCODING on pipes.
            "--encoding",
            "utf-8",
            "--newline"
        );
        if s.speed == 1 {
            add!("--retry-sleep", 5)
        }
        if !s.rate.trim().is_empty() {
            add!("--limit-rate", s.rate)
        }
        let media = temp.join("media.txt");
        let subtitles = temp.join("subs.txt");
        let audio = temp.join("audio.txt");
        let staged = temp.join("archive.txt");
        let q = s.quality;
        if q < 7 {
            add!("--print-to-file", "after_move:filepath", media.display())
        }
        if q >= 7 || s.subs != 0 {
            add!(
                "--print-to-file",
                "before_dl:%(requested_subtitles.:.filepath)#l",
                subtitles.display()
            )
        }
        if tools.paths[DENO].is_file() {
            add!(
                "--js-runtimes",
                format!("deno:{}", tools.paths[DENO].display())
            )
        }
        if tools.paths[FFMPEG].is_file() {
            add!("--ffmpeg-location", tools.paths[FFMPEG].display())
        }
        match item.mode {
            1 => add!("--no-playlist"),
            2 => add!("--yes-playlist"),
            _ => {}
        }
        let trim = s.trim.contains(&true);
        let reason = if item.list {
            Some("недоступен для плейлистов")
        } else if trim {
            Some("рассинхронизируется с обрезкой ролика")
        } else if s.sponsor == 2 {
            Some("рассинхронизируется со SponsorBlock remove")
        } else {
            None
        };
        let translate = s.translate && (1..=6).contains(&q) && reason.is_none();
        if s.translate
            && let Some(reason) = reason
        {
            warnings.push(format!("AI-перевод отключён: {reason}."))
        }
        let mut template = if item.list {
            &s.list_template
        } else {
            &s.template
        }
        .replace('/', "\\");
        let from = if s.trim[0] { s.times[0].as_str() } else { "0" };
        let to = if s.trim[1] {
            s.times[1].as_str()
        } else {
            "inf"
        };
        let mut variant = if q == 0 {
            format!("-audio-{}", AUDIO[s.audio])
        } else {
            String::new()
        };
        if trim {
            variant.push_str(&format!("-{from}-{to}").replace(':', "_"))
        }
        if let Some(dot) = template.rfind('.') {
            template.insert_str(dot, &variant)
        }
        let (template, long_path) = limit(&s.folder, &template);
        if template.contains("%(file_identity)") {
            add!(
                "--parse-metadata",
                "id:%(file_identity)s",
                "--replace-in-metadata",
                "file_identity",
                "_",
                "__",
                "--replace-in-metadata",
                "file_identity",
                "([A-Z])",
                r"_\1",
                "--replace-in-metadata",
                "file_identity",
                "^",
                "v"
            )
        }
        add!("-o", s.folder.join(template).display());
        match s.cookies {
            1 => add!("--cookies-from-browser", s.browser),
            2 if !s.cookie_file.trim().is_empty() => {
                let path = tools.base.join(&s.cookie_file);
                if path.is_file() {
                    add!("--cookies", path.display())
                } else {
                    warnings.push(format!("WARN: cookie-файл не найден: {}", path.display()))
                }
            }
            _ => {}
        }
        let mut archive = None;
        if q >= 7 {
            add!(
                "--write-subs",
                "--write-auto-subs",
                "--sub-langs",
                if q == 7 { "ru" } else { "en" },
                "--sub-format",
                s.subtitle_format,
                "--skip-download"
            );
            if trim {
                warnings.push("Субтитры относятся к полной записи, без обрезки.".into())
            }
        } else {
            let preset = if s.format == 0 && item.platform == "YouTube" {
                1
            } else {
                s.format
            };
            add!("-f", PRESETS[preset][q]);
            if q == 0 {
                add!("--extract-audio", "--audio-quality", 0);
                if s.audio != 0 {
                    add!("--audio-format", AUDIO[s.audio])
                }
            }
            if s.use_archive && !retry {
                let path = s.folder.join(format!("{}{variant}", s.archive));
                if let Some(parent) = path.parent() {
                    fs::create_dir_all(parent)?
                }
                if translate || q == 0 {
                    if path.is_file() {
                        fs::copy(&path, &staged)?;
                    }
                    add!("--download-archive", staged.display());
                } else {
                    add!("--download-archive", path.display())
                }
                archive = Some(path);
            }
            add!("--embed-metadata", "--embed-chapters");
            if s.sponsor != 0 {
                add!(format!("--sponsorblock-{}", SPONSOR[s.sponsor]), "all")
            }
            if s.subs != 0 {
                add!(
                    "--write-subs",
                    "--write-auto-subs",
                    "--sub-langs",
                    s.subtitle_lang
                );
                if trim {
                    warnings.push("Субтитры относятся к полной записи. Сохраняю их отдельно без встраивания в фрагмент.".into())
                } else if s.subs == 2 {
                    add!("--embed-subs")
                }
            }
        }
        if item.list {
            if !s.first.is_empty() {
                add!("--playlist-start", s.first)
            }
            if !s.last.is_empty() {
                add!("--playlist-end", s.last)
            }
        }
        if trim {
            add!("--download-sections", format!("*{from}-{to}"));
            if s.exact {
                add!("--force-keyframes-at-cuts")
            }
        }
        if q == 0 {
            add!(
                "--print-to-file",
                "after_move:%(extractor_key)s\t%(id)s\t%(filepath)s",
                audio.display()
            )
        }
        add!("--", item.url);
        Ok(Self {
            args,
            warnings,
            long_path,
            archive,
            translate,
            media,
            subtitles,
            audio,
            staged,
        })
    }
}
