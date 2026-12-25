use anyhow::{Context, Result, bail, ensure};
use regex_lite::Regex;
use std::{
    collections::BTreeMap,
    env, fs,
    path::{Path, PathBuf},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Video,
    Audio,
    Copy,
    Frames,
    Sheet,
    Extract,
    Merge,
    Asr,
}

pub const MODES: [(&str, Mode, &str); 5] = [
    ("options.merge_files", Mode::Merge, "Объединить файлы"),
    (
        "options.extract_audio_copy",
        Mode::Extract,
        "Извлечь звук без перекодирования",
    ),
    ("options.create_frame", Mode::Frames, "Извлечь кадры"),
    ("options.copy_codecs", Mode::Copy, "Без перекодирования"),
    ("options.audio_only", Mode::Audio, "Только аудио"),
];

#[derive(Clone)]
pub struct Config {
    pub base: PathBuf,
    pub ff: PathBuf,
    pub curl: PathBuf,
    pub selected: Vec<PathBuf>,
    pub warnings: Vec<String>,
    data: BTreeMap<String, String>,
}

use video_common::ini::parse;

pub fn locate(base: &Path, name: &str) -> PathBuf {
    let local = base.join(name);
    if local.is_file() {
        return local;
    }
    env::split_paths(&env::var_os("PATH").unwrap_or_default())
        .filter(|p| p.is_absolute())
        .map(|p| p.join(name))
        .find(|p| p.is_file())
        .unwrap_or(local)
}

pub fn valid(pattern: &str, value: &str) -> bool {
    Regex::new(pattern).unwrap().is_match(value)
}
pub fn seconds(v: &str) -> Result<u32> {
    ensure!(
        valid(r"^[0-9]{1,2}[:-][0-5]?[0-9][:-][0-5]?[0-9]$", v),
        "Время «{v}» должно быть в формате чч:мм:сс"
    );
    Ok(v.split([':', '-'])
        .fold(0, |t, x| t * 60 + x.parse::<u32>().unwrap()))
}
pub fn clock(t: u64) -> String {
    format!("{:02}:{:02}:{:02}", t / 3600, t / 60 % 60, t % 60)
}
pub fn yes(v: bool) -> &'static str {
    if v { "yes" } else { "no" }
}
impl Config {
    pub fn load(base: PathBuf) -> Result<Self> {
        let file = base.join("config.ini");
        let s = if file.exists() {
            fs::read_to_string(&file).context("Не удалось прочитать config.ini (UTF-8)")?
        } else {
            String::new()
        };
        Ok(Self::from_ini(base, &s))
    }
    pub fn from_ini(base: PathBuf, s: &str) -> Self {
        let mut warnings = vec![];
        let mut data = parse(
            include_str!(concat!(env!("OUT_DIR"), "/defaults.ini")),
            &mut warnings,
        );
        for (k, v) in parse(s, &mut warnings) {
            if k != "split.silence_threshold"
                && v.is_empty()
                && data.get(&k).is_some_and(|d| d.starts_with(['+', '-']))
            {
                continue;
            }
            data.insert(k, v);
        }
        let curl = env::var("CURL_BIN")
            .ok()
            .filter(|s| !s.is_empty())
            .unwrap_or("curl.exe".into());
        let mut c = Self {
            ff: locate(&base, "ffmpeg.exe"),
            curl: locate(&base, &curl),
            base,
            selected: vec![],
            warnings,
            data,
        };
        if !matches!(c.get("options.contact_sheet"), "0" | "") {
            c.set("options.create_frame", "yes")
        }
        if c.get("audio.tracks").is_empty() {
            c.set("audio.tracks", "auto")
        }
        for (k, v) in [
            ("remote.prefer", "auto"),
            ("remote.wait_timeout", "1800"),
            ("remote.stall_timeout", "900"),
            ("remote.on_failure", "abort"),
            ("asr.audio_track", "1"),
            ("asr.diarize", "yes"),
        ] {
            if c.get(k).is_empty() {
                c.set(k, v)
            }
        }
        for k in [
            "audio.codec",
            "video.codec",
            "video.subtitles",
            "video.container",
            "audio.normalize",
            "gpu.hw_accel",
            "video.keep_aspect_ratio",
            "audio.tracks",
            "remote.prefer",
            "remote.on_failure",
        ] {
            c.set(k, c.get(k).to_ascii_lowercase())
        }
        c
    }
    pub fn get(&self, key: &str) -> &str {
        self.data.get(key).map_or("", String::as_str)
    }
    pub fn set(&mut self, key: &str, val: impl Into<String>) {
        self.data.insert(key.into(), val.into());
    }
    pub fn val(&self, key: &str) -> &str {
        let s = self.get(key);
        s.strip_prefix(['+', '-']).unwrap_or(s)
    }
    pub fn flag(&self, key: &str) -> Option<&str> {
        let s = self.get(key);
        (!s.starts_with('-') && !s.is_empty()).then(|| self.val(key))
    }
    pub fn on(&self, key: &str) -> bool {
        self.get(key).eq_ignore_ascii_case("yes")
    }
    pub fn mode(&self) -> Mode {
        if self.on("asr.enabled") {
            return Mode::Asr;
        }
        for (k, m, _) in MODES {
            if self.on(k) {
                return if m == Mode::Frames
                    && !matches!(self.get("options.contact_sheet"), "" | "0")
                {
                    Mode::Sheet
                } else {
                    m
                };
            }
        }
        Mode::Video
    }
    pub fn dry(&self) -> bool {
        self.on("other.dry_run")
    }
    pub fn overwrite(&self) -> bool {
        self.on("options.overwrite_existing")
    }
    pub fn remote(&self) -> bool {
        self.mode() == Mode::Video && self.on("remote.enabled")
    }
    pub fn path(&self, key: &str) -> PathBuf {
        let path = self.get(key).trim().trim_matches('"');
        std::path::absolute(self.base.join(path)).unwrap_or_else(|_| self.base.join(path))
    }
    pub fn dest(&self) -> PathBuf {
        self.path("folders.destination")
    }
    pub fn src(&self) -> PathBuf {
        self.path("folders.source")
    }
    pub fn speed(&self) -> f64 {
        if self.mode() == Mode::Copy {
            1.0
        } else {
            self.flag("speed.playback_speed")
                .and_then(|s| s.parse().ok())
                .unwrap_or(1.0)
        }
    }
    pub fn keep(&self) -> bool {
        self.flag("video.keep_aspect_ratio") == Some("yes")
    }
    pub fn container(&self) -> &str {
        match self.flag("video.container").unwrap_or("mp4") {
            "m4v" => "mp4",
            "mpg" => "mpeg",
            "wmv" => "asf",
            "mts" | "m2ts" => "mpegts",
            v => v,
        }
    }
    pub fn threads(&self) -> &str {
        self.flag("performance.threads").unwrap_or("1")
    }
    pub fn validate(&self) -> Result<()> {
        ensure!(
            !self.get("other.format_files_in").trim().is_empty(),
            "Укажите расширения format_files_in"
        );
        ensure!(
            !self.get("folders.source").trim().is_empty() && self.src().is_dir(),
            "Папка источника не найдена: {}",
            self.src().display()
        );
        ensure!(
            !self.get("folders.destination").trim().is_empty(),
            "Укажите папку назначения"
        );
        ensure!(
            self.ff.is_file() || self.remote(),
            "Не найден ffmpeg.exe: {}",
            self.ff.display()
        );
        let mode = self.mode();
        if mode == Mode::Asr {
            ensure!(
                valid("^[1-9][0-9]{0,3}$", self.get("asr.audio_track")),
                "Номер дорожки ASR — 1–9999"
            );
            return Ok(());
        }
        if self.remote() {
            ensure!(
                self.get("audio.tracks") == "auto",
                "Выбор аудиодорожек доступен только локально"
            );
            ensure!(
                self.ff.is_file() || !self.on("split.split_by_silence"),
                "Для нарезки по тишине нужен локальный ffmpeg.exe"
            );
        }
        match mode {
            Mode::Sheet => {
                ensure!(
                    matches!(self.get("options.contact_sheet").parse::<u32>(), Ok(2..=36)),
                    "Обзорный лист — от 2 до 36 кадров"
                );
                return Ok(());
            }
            Mode::Frames => {
                ensure!(
                    valid("^[1-9][0-9]{0,4}$", self.get("options.frame_interval")),
                    "Интервал кадров — 1–99999 с"
                );
                return Ok(());
            }
            Mode::Extract | Mode::Merge => return Ok(()),
            _ => (),
        }
        if let Some(v) = self.flag("split.start") {
            seconds(v)?;
        }
        if let Some(v) = self.flag("split.length") {
            ensure!(seconds(v)? > 0, "Длительность должна быть больше нуля")
        }
        let number = r"^[0-9]+(\.[0-9]+)?$";
        if self.on("split.split_by_silence") {
            ensure!(
                valid(number, self.get("split.silence_duration"))
                    && valid(
                        r"^-?[0-9]+(\.[0-9]+)?(dB)?$",
                        self.get("split.silence_threshold")
                    ),
                "Проверьте длительность и порог тишины"
            )
        }
        ensure!(
            self.threads().parse::<u32>().is_ok(),
            "Число потоков должно быть целым"
        );
        if mode == Mode::Copy {
            return Ok(());
        }
        if let Some(v) = self.flag("speed.playback_speed") {
            ensure!(
                valid(number, v) && self.speed() > 0. && self.speed() <= 100.,
                "Скорость должна быть больше 0 и не больше 100"
            )
        }
        for k in [
            "audio.channels",
            "audio.bitrate",
            "audio.sampling_rate",
            "video.bitrate",
            "video.quality",
        ] {
            if (k.starts_with("video.") && mode == Mode::Audio)
                || (k.starts_with("audio.") && self.remote() && self.flag("audio.codec").is_none())
            {
                continue;
            }
            if let Some(v) = self.flag(k) {
                let n = v
                    .parse::<u32>()
                    .with_context(|| format!("{k} — укажите целое число"))?;
                ensure!(
                    k != "video.quality" || n <= 51,
                    "Качество (CRF/CQ) — от 0 до 51"
                );
                ensure!(
                    k != "audio.channels" || n > 0,
                    "Число каналов должно быть положительным"
                )
            }
        }
        for k in ["audio.codec", "video.codec"] {
            if let Some(v) = self.flag(k) {
                ensure!(
                    valid(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$", v),
                    "Неверный кодек {k}"
                )
            }
        }
        if mode == Mode::Audio {
            return Ok(());
        }
        for (k, re) in [
            ("video.container", r"^[A-Za-z0-9][A-Za-z0-9_-]*$"),
            ("video.resolution", r"^[0-9]+x[0-9]+$"),
            ("video.rotation", "^[0-3]$"),
            ("video.subtitles", "^(burn|meta)$"),
            ("video.framerate", number),
        ] {
            if let Some(v) = self.flag(k) {
                ensure!(valid(re, v), "Проверьте {k}")
            }
        }
        ensure!(
            valid("^(auto|all|[1-9][0-9]{0,3})$", self.get("audio.tracks")),
            "Дорожки — Авто, Все или номер с единицы"
        );
        if self.container() == "webm" {
            if let Some(v) = self.flag("video.codec")
                && !matches!(
                    v,
                    "libvpx" | "libvpx-vp9" | "vp8" | "vp9" | "libsvtav1" | "libaom-av1"
                )
                && !v.starts_with("av1")
            {
                bail!("Для WebM нужен VP8, VP9 или AV1")
            }
            if let Some(v) = self.flag("audio.codec") {
                ensure!(
                    matches!(v, "libopus" | "opus" | "libvorbis" | "vorbis"),
                    "Для WebM нужен Opus или Vorbis"
                )
            }
        }
        Ok(())
    }
}
