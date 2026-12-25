use crate::{
    config::*,
    plan::Plan,
    process::{command, display_arg, execute},
    tools::*,
    translate::{self, Mix},
};
use anyhow::{Context, Result, bail, ensure};
use std::{
    collections::HashSet,
    env, fs,
    io::{self, Write},
    path::{Path, PathBuf},
    process::Command,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::Sender,
    },
};

pub const WHITE: u32 = 0xffffff;
pub const RED: u32 = 0x0000ff;
pub const YELLOW: u32 = 0x00ffff;
pub const GREEN: u32 = 0x90ee90;
pub const CYAN: u32 = 0xffff00;
pub const GRAY: u32 = 0x696969;

pub enum Event {
    Ready(Box<Tools>, Option<String>),
    Update(Result<(String, String)>),
    Log(String, u32),
    Progress(usize),
    Command(String),
    Translating,
    LongPath,
    Mix(Mix, Sender<Option<[f64; 2]>>),
    Done(Item),
}

pub fn nonempty(path: &Path) -> bool {
    path.metadata().is_ok_and(|m| m.is_file() && m.len() > 0)
}

fn lines(path: &Path) -> Result<Vec<String>> {
    match fs::read_to_string(path) {
        Ok(text) => Ok(text
            .trim_start_matches('\u{feff}')
            .lines()
            .filter(|l| !l.trim().is_empty())
            .map(String::from)
            .collect()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
        Err(e) => Err(e.into()),
    }
}

fn append_archive(path: &Path, entries: Vec<String>) -> Result<()> {
    let mut known: HashSet<_> = lines(path)?.into_iter().collect();
    let mut delta = String::new();
    for entry in entries {
        if !entry.is_empty() && known.insert(entry.clone()) {
            delta.push_str(&entry);
            delta.push_str("\r\n")
        }
    }
    if !delta.is_empty() {
        let mut file = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)?;
        file.write_all(delta.as_bytes())?;
    }
    Ok(())
}

pub fn extension(path: &Path) -> String {
    path.extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_ascii_lowercase()
}

pub(crate) fn audio_only_webm(probe: &Path, path: &Path, stop: &AtomicBool) -> bool {
    let mut cmd = command(probe);
    cmd.args([
        "-v",
        "error",
        "-show_entries",
        "stream=codec_type",
        "-of",
        "csv=p=0",
    ])
    .arg(path);
    let (mut audio, mut video) = (false, false);
    let code = execute(&mut cmd, stop, 30, |err, stream| {
        if !err {
            audio |= stream == "audio";
            video |= stream == "video";
        }
    });
    matches!(code, Ok(0)) && audio && !video
}

fn check_audio(plan: &Plan, format: &str, probe: &Path, stop: &AtomicBool) -> Result<bool> {
    let mut entries = Vec::new();
    let mut ok = true;
    for row in lines(&plan.audio)? {
        let mut fields = row.splitn(3, '\t');
        let (Some(provider), Some(id), Some(path)) = (fields.next(), fields.next(), fields.next())
        else {
            ok = false;
            continue;
        };
        let path = Path::new(path);
        let ext = extension(path);
        if !nonempty(path)
            || (format != "best" && ext != format)
            || !(matches!(
                ext.as_str(),
                "mp3" | "m4a" | "opus" | "ogg" | "flac" | "wav" | "aac" | "vorbis" | "weba"
            ) || ext == "webm" && audio_only_webm(probe, path, stop))
        {
            ok = false;
        } else {
            entries.push(format!("{} {id}", provider.to_lowercase()))
        }
    }
    if entries.is_empty() {
        return Ok(ok && plan.archive.as_deref().is_some_and(nonempty));
    }
    if let Some(path) = &plan.archive {
        append_archive(path, entries)?
    }
    Ok(ok)
}

#[test]
fn archive_contains_only_confirmed_tracks_once() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("audio.mp3");
    let archive = dir.path().join("archive.txt");
    fs::write(&path, "data").unwrap();
    let report = dir.path().join("tracks");
    fs::write(
        &report,
        format!("Youtube\tA\t{}\nYoutube\tB\tmissing.mp3\n", path.display()),
    )
    .unwrap();
    let p = Plan {
        args: vec![],
        warnings: vec![],
        long_path: false,
        archive: Some(archive.clone()),
        translate: false,
        media: PathBuf::new(),
        subtitles: PathBuf::new(),
        audio: report,
        staged: PathBuf::new(),
    };
    for _ in 0..2 {
        assert!(!check_audio(&p, "mp3", Path::new(""), &Default::default()).unwrap());
    }
    assert_eq!(lines(&archive).unwrap(), ["youtube A"]);
    fs::write(&p.audio, "").unwrap();
    assert!(check_audio(&p, "mp3", Path::new(""), &Default::default()).unwrap());
    fs::write(&archive, "").unwrap();
    assert!(!check_audio(&p, "mp3", Path::new(""), &Default::default()).unwrap());
    fs::remove_file(&archive).unwrap();
    assert!(!check_audio(&p, "mp3", Path::new(""), &Default::default()).unwrap());
}

fn mask_proxy(line: &str, proxy: &Proxy) -> String {
    static URL: std::sync::LazyLock<regex_lite::Regex> = std::sync::LazyLock::new(|| {
        regex_lite::Regex::new(r"([a-zA-Z][a-zA-Z0-9+.-]*://)[^/\s]+:[^/\s]+@").unwrap()
    });
    let mut text = line.to_owned();
    if proxy.auth() {
        if let Some(url) = proxy.url() {
            text = text.replace(&url, "[прокси]");
        }
        text = text.replace(&format!("{}:{}@", proxy.user, proxy.pass), "***@");
    }
    URL.replace_all(&text, "${1}***@").into_owned()
}

#[test]
fn log_masks_proxy_variants() {
    let proxy = Proxy {
        user: "name".into(),
        pass: "p@ss".into(),
        ..Default::default()
    };
    assert_eq!(
        mask_proxy(
            &format!("http://{}@example.org  name:p@ss@host", "name:p%40ss"),
            &proxy
        ),
        "http://***@example.org  ***@host"
    );
}

pub struct Job {
    pub tools: Tools,
    pub s: Settings,
    pub stop: Arc<AtomicBool>,
    pub tx: Sender<Event>,
}

impl Job {
    pub fn send(&self, event: Event) {
        let _ = self.tx.send(event);
    }
    pub fn log(&self, message: impl Into<String>, color: u32) {
        self.send(Event::Log(message.into(), color))
    }
    pub fn stopped(&self) -> bool {
        self.stop.load(Ordering::Acquire)
    }
    pub fn net_command(&self, tool: usize) -> Command {
        let mut cmd = command(&self.tools.paths[tool]);
        cmd.current_dir(&self.tools.base);
        if let Some(url) = self.s.proxy.url() {
            for name in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] {
                cmd.env(name, &url);
            }
        }
        cmd
    }
    pub fn run(&self, mut item: Item, retry: bool) {
        item.status = "ошибка загрузки";
        let result = self.download(&mut item, retry);
        if self.stopped() {
            item.status = "остановлено"
        } else if let Err(e) = result {
            self.log(
                format!("Ошибка: [{}]  {}\n{e:#}", item.platform, item.url),
                RED,
            )
        } else if item.status == "готово" {
            self.log(format!("Готово: [{}]  {}", item.platform, item.url), GREEN)
        }
        self.send(Event::Done(item));
    }

    fn download(&self, item: &mut Item, retry: bool) -> Result<()> {
        let s = &self.s;
        fs::create_dir_all(&s.folder).context("Не удалось создать папку назначения")?;
        let temp = tempfile::Builder::new().prefix("downloader-").tempdir()?;
        let plan = Plan::new(&self.tools, s, item, retry, temp.path())?;
        if plan.long_path {
            self.send(Event::LongPath)
        }
        for w in &plan.warnings {
            self.log(w, YELLOW)
        }
        let cmdline = std::iter::once(display_arg(&self.tools.paths[DLP].to_string_lossy()))
            .chain(plan.args.iter().map(|s| display_arg(s)))
            .collect::<Vec<_>>()
            .join(" ");
        self.log(format!("Команда: {cmdline}"), GRAY);
        self.send(Event::Command(cmdline));
        let mut cmd = self.net_command(DLP);
        cmd.env("PYTHONIOENCODING", "utf-8").args(&plan.args);
        let mut unpack = false;
        let mut last = None;
        let code = execute(&mut cmd, &self.stop, 0, |stderr, line| {
            if stderr {
                let lower = line.to_ascii_lowercase();
                unpack |= ["extract", "unpack", ".dll", "pyinstaller"]
                    .iter()
                    .any(|tag| lower.contains(tag));
                self.log(mask_proxy(line, &s.proxy), YELLOW);
            } else if let Some(pct) = line
                .strip_prefix("[download]")
                .and_then(|s| s.trim().split_once('%'))
                .and_then(|(p, _)| p.parse::<f64>().ok())
                .map(|p| p as usize)
            {
                if last != Some(pct) {
                    self.send(Event::Progress(pct.min(100)));
                    last = Some(pct)
                }
            } else {
                let color = if line.contains("[download] Destination:") {
                    GREEN
                } else if line.contains("[Merger]")
                    || line.contains("[info]") && line.contains("Merging")
                {
                    CYAN
                } else {
                    WHITE
                };
                self.log(mask_proxy(line, &s.proxy), color)
            }
        })?;
        let media = lines(&plan.media)?;
        let subs = lines(&plan.subtitles)?;
        item.files = media
            .iter()
            .chain(&subs)
            .map(PathBuf::from)
            .filter(|p| nonempty(p))
            .collect();
        if s.quality == 0 {
            item.status = "ошибка архива";
            if !check_audio(&plan, AUDIO[s.audio], &self.tools.paths[PROBE], &self.stop)?
                || (!media.is_empty() && !nonempty(&plan.audio))
            {
                item.status = "нет аудио";
                bail!("Нет аудиофайла в выбранном формате")
            }
            item.status = "ошибка загрузки";
        }
        if !matches!(code, 0 | 101) {
            if unpack {
                self.log(
                    format!(
                        "При ошибке распаковки проверьте TEMP={} и папку {}.",
                        env::temp_dir().display(),
                        s.folder.display()
                    ),
                    YELLOW,
                )
            }
            bail!("yt-dlp завершился с кодом {code}")
        }
        if code == 101 {
            self.log(
                "yt-dlp остановил загрузку штатно (код 101: --max-downloads/--break-on-*).",
                YELLOW,
            )
        }
        self.send(Event::Progress(100));
        if s.quality >= 7 && item.files.is_empty() {
            item.status = "нет титров";
            bail!("Нет субтитров для выбранного языка.")
        }
        if plan.archive.is_some() && media.is_empty() {
            item.status = "в архиве";
            self.log(
                format!(
                    "Пропущено (уже в архиве): [{}]  {}",
                    item.platform, item.url
                ),
                YELLOW,
            );
            return Ok(());
        }
        if item.files.is_empty() || (s.quality < 7 && !media.iter().any(|p| nonempty(Path::new(p))))
        {
            item.status = "файл не получен";
            bail!("yt-dlp не сообщил о сохранённом файле")
        }
        if retry {
            for file in &item.files {
                self.log(format!("Файл: {}", file.display()), WHITE)
            }
        }
        if plan.translate {
            item.status = "оригинал без перевода";
            let video = media
                .iter()
                .map(Path::new)
                .find(|p| nonempty(p) && matches!(extension(p).as_str(), "mp4" | "mkv" | "webm"))
                .context("Нет видео для перевода")?;
            self.send(Event::Translating);
            if let Some(file) = translate::run(self, video, &item.url)
                .context("AI-перевод не выполнен, оригинал сохранён.")?
            {
                item.files.push(file)
            }
            if let Some(archive) = &plan.archive {
                item.status = "ошибка архива";
                ensure!(plan.staged.is_file(), "Нет временного архива");
                append_archive(archive, lines(&plan.staged)?)?;
            }
        }
        item.status = "готово";
        Ok(())
    }
}
