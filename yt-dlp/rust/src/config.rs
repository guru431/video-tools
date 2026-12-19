use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, percent_decode_str, utf8_percent_encode};
use regex_lite::Regex;
use std::{
    collections::HashMap,
    env, fs,
    path::{Path, PathBuf},
};

include!(concat!(env!("OUT_DIR"), "/formats.rs"));
pub const HEIGHTS: [&str; 7] = ["audio", "360", "480", "720", "1080", "1440", "2160"];
pub const AUDIO: [&str; 6] = ["best", "mp3", "m4a", "opus", "flac", "wav"];
pub const SPONSOR: [&str; 3] = ["off", "mark", "remove"];
pub const SUBS: [&str; 3] = ["off", "sidecar", "embed"];
pub const MODES: [&str; 3] = ["dual_track", "mix", "replace"];
pub const VOICES: [&str; 2] = ["live", "tts"];
pub const LANGS: [&str; 3] = ["ru", "en", "kk"];
pub const PROXY: [&str; 7] = [
    "нет", "https", "http", "socks5", "socks5h", "socks4", "socks4a",
];

#[derive(Clone, Default)]
pub struct Proxy {
    pub kind: String,
    pub host: String,
    pub port: String,
    pub user: String,
    pub pass: String,
}
impl Proxy {
    fn parse(raw: &str) -> Option<Self> {
        let pattern = Regex::new(r"(?i)^(https?|socks5h|socks4a|socks[45]?)://(?:([^:]+):(.+)@)?(\[[^]]+\]|[^@:/\s]+)(?::([0-9]+))?/?$").unwrap();
        let m = pattern.captures(raw)?;
        let field = |i| m.get(i).map_or("", |s| s.as_str());
        let decode = |i| {
            percent_decode_str(field(i))
                .decode_utf8_lossy()
                .into_owned()
        };
        Some(Self {
            kind: field(1).to_lowercase(),
            user: decode(2),
            pass: decode(3),
            host: field(4).into(),
            port: field(5).into(),
        })
    }
    pub fn enabled(&self) -> bool {
        self.kind != "нет" && !self.kind.is_empty() && !self.host.trim().is_empty()
    }
    pub fn auth(&self) -> bool {
        !self.user.trim().is_empty() && !self.pass.trim().is_empty()
    }
    pub fn address(&self) -> String {
        if self.port.trim().is_empty() {
            self.host.clone()
        } else {
            format!("{}:{}", self.host, self.port)
        }
    }
    pub fn url(&self) -> Option<String> {
        if !self.enabled() {
            return None;
        }
        const ESCAPE: &AsciiSet = &NON_ALPHANUMERIC
            .remove(b'-')
            .remove(b'.')
            .remove(b'_')
            .remove(b'~');
        let prefix = if self.auth() {
            format!(
                "{}:{}@",
                utf8_percent_encode(&self.user, ESCAPE),
                utf8_percent_encode(&self.pass, ESCAPE)
            )
        } else {
            String::new()
        };
        Some(format!("{}://{prefix}{}", self.kind, self.address()))
    }
}

#[derive(Clone)]
pub struct Settings {
    pub folder: PathBuf,
    pub template: String,
    pub list_template: String,
    pub quality: usize,
    pub format: usize,
    pub audio: usize,
    pub sponsor: usize,
    pub subs: usize,
    pub subtitle_lang: String,
    pub subtitle_format: String,
    pub proxy: Proxy,
    pub cookies: usize,
    pub browser: String,
    pub cookie_file: String,
    pub translate: bool,
    pub lang: usize,
    pub mode: usize,
    pub voice: usize,
    pub keep_original: bool,
    pub orig_lang: String,
    pub levels: [f64; 2],
    pub timeout: u64,
    pub playlist: usize,
    pub first: String,
    pub last: String,
    pub trim: [bool; 2],
    pub times: [String; 2],
    pub exact: bool,
    pub use_archive: bool,
    pub archive: String,
    pub continue_on_error: bool,
    pub speed: usize,
    pub rate: String,
}

fn expand_home(value: String) -> String {
    if let Ok(rest) = Path::new(&value).strip_prefix("~")
        && let Some(home) = env::var_os("HOME")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .or_else(env::home_dir)
    {
        return home.join(rest).to_string_lossy().into_owned();
    }
    value
}

impl Settings {
    pub fn load(base: &Path) -> (Self, Vec<String>) {
        let config = env::var_os("YTDLP_CONFIG")
            .filter(|p| !p.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| base.join("config.ini"));
        match fs::read_to_string(config) {
            Ok(raw) => Self::parse(base, &raw),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Self::parse(base, ""),
            Err(e) => (
                Self::parse(base, "").0,
                vec![format!("Ошибка чтения config.ini: {e}")],
            ),
        }
    }

    pub fn parse(base: &Path, raw: &str) -> (Self, Vec<String>) {
        let mut warnings = Vec::new();
        let mut ini = HashMap::new();
        let mut section = String::new();
        let var = Regex::new(r"\$\{([^}]*)\}").unwrap();
        let name = Regex::new(r"^[A-Za-z_][A-Za-z_0-9]*$").unwrap();
        let quoted = Regex::new(r#"^("[^"]*"|'[^']*')\s*(?:#.*)?$"#).unwrap();
        let comment = Regex::new(r"\s+#.*$").unwrap();
        for line in raw.trim_start_matches('\u{feff}').lines().map(str::trim) {
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(s) = line.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
                section = s.to_lowercase();
                continue;
            }
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            let v = value.trim();
            let mut value = if let Some(m) = quoted.captures(v) {
                m[1].to_owned()
            } else if v.starts_with(['\'', '"']) {
                v.to_owned()
            } else {
                comment.replace(v, "").into_owned()
            };
            for _ in 0..32 {
                let Some(m) = var.captures(&value) else { break };
                let key = &m[1];
                if !name.is_match(key) {
                    warnings.push(format!(
                        "config.ini: недопустимое имя переменной окружения «{key}»."
                    ));
                    break;
                }
                let subst = env::var(key).unwrap_or_default();
                if subst.is_empty() {
                    warnings.push(format!("config.ini: переменная окружения {key} не задана — подставлена пустая строка."));
                }
                value = value.replace(&m[0], &subst);
            }
            let v = value.trim();
            let v = if v.len() >= 2
                && (v.starts_with('"') && v.ends_with('"')
                    || v.starts_with('\'') && v.ends_with('\''))
            {
                &v[1..v.len() - 1]
            } else {
                v
            };
            ini.entry(format!("{section}.{}", key.trim().to_lowercase()))
                .or_insert_with(|| v.to_owned());
        }
        let get = |k: &str, d: &str| ini.get(k).cloned().unwrap_or_else(|| d.to_owned());
        let proxy_raw = get("proxy.url", "");
        let proxy = Proxy::parse(&proxy_raw).unwrap_or_else(|| {
            if !proxy_raw.trim().is_empty() {
                warnings.push(
                    "Прокси не распознан. Прокси ВЫКЛЮЧЕН — загрузка пойдёт напрямую.".into(),
                );
            }
            Proxy::default()
        });
        let timeout = get("translation.timeout_sec", "900");
        let timeout = timeout
            .parse::<u64>()
            .ok()
            .filter(|_| !timeout.starts_with('+'))
            .unwrap_or_else(|| {
                warnings.push(
                    "[translation] timeout_sec — ожидается целое число секунд. Использую 900."
                        .into(),
                );
                900
            });
        let times = [get("trim.start", "-00:00:00"), get("trim.end", "-00:01:00")];
        let trim = times.each_ref().map(|t| t.starts_with('+'));
        let times = std::array::from_fn(|i| {
            if times[i].is_empty() {
                ["00:00:00", "00:01:00"][i].into()
            } else {
                times[i]
                    .strip_prefix(['-', '+'])
                    .unwrap_or(&times[i])
                    .into()
            }
        });
        let mut choice = |k: &str, items: &[&str], default: usize| {
            let v = get(k, items[default]);
            items
                .iter()
                .position(|item| item.eq_ignore_ascii_case(&v))
                .unwrap_or_else(|| {
                    warnings.push(format!(
                        "{k} = «{v}» — допустимо: {}. Использую {}.",
                        items.join(", "),
                        items[default]
                    ));
                    default
                })
        };
        let level = |k: &str, default: f64| {
            get(k, "")
                .replace(',', ".")
                .parse::<f64>()
                .ok()
                .filter(|v| v.is_finite())
                .unwrap_or(default)
                .max(0.)
        };
        let sub_formats = ["vtt", "srt", "ass", "best"];
        let bools = [
            "false", "true", "no", "yes", "off", "on", "0", "1", "-", "+",
        ];
        let settings = Self {
            folder: base.join(expand_home(get("output.base_dir", "_video_"))),
            template: get(
                "output.template",
                "%(uploader)s/%(upload_date)s - %(title).100U [%(file_identity)s].%(ext)s",
            ),
            list_template: get(
                "output.playlist_template",
                "%(uploader)s/%(playlist)s/%(playlist_index)03d - %(title).100U [%(file_identity)s].%(ext)s",
            ),
            quality: choice("download.default_quality", &HEIGHTS, 3),
            format: choice("download.format_preset", &FORMATS, 0),
            audio: choice("download.audio_format", &AUDIO, 0),
            sponsor: choice("download.sponsorblock", &SPONSOR, 0),
            subs: choice("subtitles.download_with_video", &SUBS, 0),
            subtitle_lang: get("subtitles.lang", "ru"),
            subtitle_format: sub_formats[choice("subtitles.format", &sub_formats, 0)].into(),
            proxy,
            cookies: choice("cookies.method", &["none", "browser", "file"], 0),
            browser: get("cookies.browser", "chrome"),
            cookie_file: expand_home(get("cookies.file", "youtube_cookies.txt")),
            translate: choice("translation.enabled", &bools, 0) % 2 == 1,
            lang: choice("translation.target_lang", &LANGS, 0),
            mode: choice("translation.mode", &MODES, 1),
            voice: choice("translation.voice_style", &VOICES, 0),
            keep_original: choice("translation.keep_original", &bools, 0) % 2 == 1,
            orig_lang: get("translation.original_lang", "en"),
            levels: [
                level("translation.original_volume", 0.3),
                level("translation.translation_volume", 1.),
            ],
            timeout,
            playlist: choice("download.playlist", &["auto", "single", "full"], 0),
            first: String::new(),
            last: String::new(),
            trim,
            times,
            exact: choice("trim.force_keyframes", &bools, 0) % 2 == 1,
            use_archive: choice("download.use_archive", &bools, 1) % 2 == 1,
            archive: expand_home(get("download.archive_file", "download_archive.txt")),
            continue_on_error: choice("download.continue_on_error", &bools, 1) % 2 == 1,
            speed: choice("network.speed_profile", &["normal", "careful", "fast"], 0),
            rate: get("network.limit_rate", ""),
        };
        (settings, warnings)
    }

    pub fn invalid_range(&self, list: bool) -> Option<usize> {
        if list {
            for (i, s) in [&self.first, &self.last].iter().enumerate() {
                if !s.is_empty()
                    && (s.starts_with('0') || s.len() > 9 || !s.bytes().all(|c| c.is_ascii_digit()))
                {
                    return Some(i);
                }
            }
            if self.first.parse::<u32>().unwrap_or(1) > self.last.parse().unwrap_or(u32::MAX) {
                return Some(1);
            }
        }
        let valid = Regex::new(r"^[0-9]+(:[0-9]+){0,2}(\.[0-9]+)?$").unwrap();
        let mut from = 0.;
        for (i, t) in self.times.iter().enumerate() {
            if !self.trim[i] {
                continue;
            }
            if !valid.is_match(t) {
                return Some(i + 2);
            }
            let secs = t.split(':').fold(0., |acc, x| {
                acc * 60. + x.parse::<f64>().unwrap_or(f64::INFINITY)
            });
            if !secs.is_finite() || i == 1 && secs <= from {
                return Some(i + 2);
            }
            from = secs;
        }
        None
    }
}

#[derive(Clone)]
pub struct Item {
    pub url: String,
    pub platform: &'static str,
    pub mode: usize,
    pub list: bool,
    pub status: &'static str,
    pub files: Vec<PathBuf>,
}

impl Item {
    pub fn parse(url: &str, mode: usize, ask: impl FnOnce() -> bool) -> Option<Self> {
        let lower = url.to_ascii_lowercase();
        let tail = lower
            .strip_prefix("https://")
            .or_else(|| lower.strip_prefix("http://"))?;
        if tail.is_empty() || url.chars().any(|c| c.is_whitespace() || c.is_control()) {
            return None;
        }
        let host = tail
            .split(['/', '?', '#'])
            .next()?
            .rsplit('@')
            .next()?
            .split(':')
            .next()?;
        let platform = [
            ("youtube.com", "YouTube"),
            ("youtu.be", "YouTube"),
            ("rutube.ru", "RuTube"),
            ("vk.com", "VK Video"),
            ("twitch.tv", "Twitch"),
            ("vimeo.com", "Vimeo"),
            ("dailymotion.com", "Dailymotion"),
        ]
        .into_iter()
        .find(|(domain, _)| {
            host == *domain || host.strip_suffix(domain).is_some_and(|s| s.ends_with('.'))
        })
        .map_or("Video", |(_, p)| p);
        let list = lower.contains("?list=") || lower.contains("&list=");
        let mixed = list
            && (lower.contains("?v=")
                || lower.contains("&v=")
                || lower.contains("/shorts/")
                || lower.contains("/youtu.be/"));
        let mode = if mixed {
            if ask() { 2 } else { 1 }
        } else {
            mode
        };
        Some(Self {
            url: url.into(),
            platform,
            mode,
            list: list && (mode != 1 || lower.contains("/playlist?")),
            status: "ожидает",
            files: Vec::new(),
        })
    }
    pub fn display(&self) -> String {
        let mode = if self.list {
            "плейлист, без перевода"
        } else {
            "ролик"
        };
        format!(
            "[{}] [{mode}] [{}] {}",
            self.status, self.platform, self.url
        )
    }
}
