use crate::{
    asr::Asr,
    config::*,
    media::*,
    remote::{Remote, Upload},
    state::*,
};
use anyhow::{Context, Result, bail, ensure};
use sha2::{Digest, Sha256};
use std::{
    cell::Cell,
    collections::{HashMap, HashSet},
    env, fs,
    io::Write,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::Sender,
    },
    thread,
    time::{Duration, Instant},
};

#[derive(Default)]
pub struct Summary {
    pub ok: usize,
    pub failed: usize,
    pub skipped: usize,
    pub fallback: usize,
    pub left: usize,
    pub bytes_in: u64,
    pub bytes_out: u64,
    pub results: Vec<PathBuf>,
}
impl Summary {
    pub fn success(&self) -> bool {
        self.failed == 0 && self.left == 0 && self.fallback == 0
    }
    pub fn text(&self) -> String {
        let mut line = format!(
            "Готово: {}   •   Пропущено: {}   •   Ошибок: {}",
            self.ok, self.skipped, self.failed
        );
        if self.fallback > 0 {
            line += &format!("   •   Посчитано локально: {}", self.fallback)
        }
        if self.left > 0 {
            line += &format!("   •   Не обработано: {}", self.left)
        }
        if self.bytes_in > 0 {
            let change = 100. - 100. * self.bytes_out as f64 / self.bytes_in as f64;
            line += &format!(
                "   •   {:.2} → {:.2} МиБ ({} {:.1}%)",
                self.bytes_in as f64 / 1048576.,
                self.bytes_out as f64 / 1048576.,
                if change >= 0. {
                    "сжатие"
                } else {
                    "рост"
                },
                change.abs()
            )
        }
        line
    }
}

pub enum Event {
    Log(String),
    Command(String),
    File(usize, usize, String),
    Counts(usize, usize, usize),
    Progress(String, u32),
    Done(Result<Summary>),
}
pub struct Work {
    pub c: Config,
    pub stop: Arc<AtomicBool>,
    pub guard: Guard,
    tx: Sender<Event>,
    fallback: Cell<usize>,
    pub fatal: Cell<bool>,
}
impl Work {
    pub fn new(c: Config, stop: Arc<AtomicBool>, tx: Sender<Event>) -> Self {
        Self {
            c,
            stop,
            tx,
            guard: Guard::default(),
            fallback: Cell::new(0),
            fatal: Cell::new(false),
        }
    }
    pub fn check(&self) -> Result<()> {
        ensure!(!self.stop.load(Ordering::Acquire), "Остановлено");
        Ok(())
    }
    pub fn sleep(&self, seconds: u64) -> Result<()> {
        let start = Instant::now();
        while start.elapsed() < Duration::from_secs(seconds) {
            self.check()?;
            thread::sleep(Duration::from_millis(100))
        }
        self.check()
    }
    pub fn log(&self, s: &str) {
        let text = if self.c.dry() {
            format!("[DRY-RUN] {s}")
        } else {
            s.into()
        };
        let _ = self.tx.send(Event::Log(text.clone()));
        if self.c.on("other.enable_log") && !self.c.get("other.log_file").is_empty() {
            let path = self.c.path("other.log_file");
            if self.guard.check(&path).is_ok()
                && let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(path)
            {
                let _ = writeln!(f, "[{}] {text}", crate::timestamp());
            }
        }
    }
    pub fn command(&self, s: String) {
        self.log(&s);
        let _ = self.tx.send(Event::Command(s));
    }
    pub fn progress(&self, phase: &str, pct: u32) {
        let _ = self.tx.send(Event::Progress(phase.into(), pct.min(100)));
    }
    fn fallback(&self, e: anyhow::Error) -> Result<()> {
        self.check()?;
        if self.c.get("remote.on_failure") != "local" || !self.c.ff.is_file() {
            return Err(e);
        }
        self.log(&format!(
            "Сбой службы: {e:#}. Перехожу на локальный FFmpeg (on_failure = local)"
        ));
        self.fallback.set(self.fallback.get() + 1);
        Ok(())
    }
    fn encoder(&self) -> Result<String> {
        let c = &self.c;
        if c.remote() || !matches!(c.mode(), Mode::Video | Mode::Audio) {
            return Ok(String::new());
        }
        let hw = if c.mode() == Mode::Video {
            gpu_encoder(c, &self.stop).unwrap_or_else(|e| {
                self.log(&format!("{e}. Выбран CPU"));
                String::new()
            })
        } else {
            String::new()
        };
        let (_, list) = capture(&c.ff, &["-hide_banner", "-encoders"], 5, &self.stop)?;
        let audio = if c.mode() == Mode::Audio {
            Some(audio_format(c).1)
        } else {
            c.flag("audio.codec")
        };
        let video = if hw.is_empty() && c.mode() == Mode::Video {
            c.flag("video.codec")
        } else {
            None
        };
        for codec in [video, audio].into_iter().flatten() {
            if codec != "copy"
                && !list
                    .lines()
                    .any(|l| l.split_whitespace().nth(1) == Some(codec))
            {
                let hint = if codec.contains("av1") && list.contains(" libaom-av1 ") {
                    " Попробуйте libaom-av1."
                } else {
                    ""
                };
                bail!("Кодек {codec} отсутствует в {}.{hint}", c.ff.display())
            }
        }
        Ok(hw)
    }
    pub fn run(mut self) -> Result<Summary> {
        self.c.validate()?;
        let c = &self.c;
        let mode = c.mode();
        let all = inputs(c, true)?;
        self.guard = Guard::new(&all);
        if c.on("other.enable_log") {
            let log = c.path("other.log_file");
            self.guard.check(&log)?;
            ensure!(
                key(&log) != key(&c.base.join("config.ini")),
                "Файл журнала совпадает с config.ini"
            );
        }
        if mode != Mode::Asr {
            let modes: Vec<_> = MODES
                .iter()
                .filter(|(k, _, _)| c.on(k))
                .map(|(_, _, s)| *s)
                .collect();
            if modes.len() > 1 {
                self.log(&format!(
                    "Включено несколько режимов. Применяется «{}»",
                    modes[0]
                ))
            }
            if let Some(v) = c.flag("audio.normalize")
                && !matches!(v, "loudnorm" | "dynaudnorm" | "none")
            {
                self.log("Неизвестный режим нормализации звука. Фильтр пропущен")
            }
            if let Some(v) = c.flag("gpu.hw_accel")
                && !matches!(v, "nvidia" | "intel" | "off")
            {
                self.log("Неизвестный ускоритель. Выбран CPU")
            }
        }
        let mut files = if c.selected.is_empty() && mode != Mode::Asr {
            all
        } else {
            inputs(c, false)?
        };
        self.check()?;
        if files.is_empty() {
            self.log("Нет файлов с расширениями из format_files_in");
            return Ok(Summary::default());
        }
        if c.flag("performance.parallel_files")
            .and_then(|n| n.parse::<usize>().ok())
            .is_some_and(|n| n > 1)
        {
            self.log("parallel_files действует только в Bash. Файлы обрабатываются последовательно")
        }
        if c.on("remote.enabled") && !c.remote() {
            self.log("Служба конвертации не используется в этом режиме")
        }
        if c.container() != c.flag("video.container").unwrap_or("mp4") && mode == Mode::Video {
            self.log(&format!("Используется контейнер {}", c.container()))
        }
        if mode == Mode::Video
            && c.flag("video.quality").is_some()
            && c.flag("video.bitrate").is_some()
        {
            self.log("Качество имеет приоритет над битрейтом")
        }
        let start = Instant::now();
        let mut sum = Summary::default();
        let hw = self.encoder()?;
        let remote = if c.remote() {
            Some(
                Remote::connect(&self)
                    .context("Проверка службы не прошла. Локальная обработка не началась")?,
            )
        } else {
            None
        };
        let asr = if mode == Mode::Asr {
            if c.on("gui.precheck") {
                let track = c.get("asr.audio_track").parse::<usize>()?;
                for p in &files {
                    self.progress(
                        &format!(
                            "Проверка дорожек — {}",
                            p.file_name().unwrap().to_string_lossy()
                        ),
                        0,
                    );
                    ensure!(
                        Info::probe(c, p, &self.stop)?.tracks.len() >= track,
                        "Нет дорожки №{track} в {}",
                        p.display()
                    );
                }
            }
            Some(Asr::connect(&self)?)
        } else {
            None
        };
        let mut claims = HashMap::new();
        let mut collisions = HashSet::new();
        let mut probes = HashMap::new();
        let merge = if mode == Mode::Merge {
            let list = files.clone();
            files.truncate(1);
            list
        } else {
            vec![]
        };
        for (i, p) in files.iter().enumerate() {
            self.check()?;
            let stem = base(c, p);
            let claim = match mode {
                Mode::Extract => {
                    let info = Info::probe(c, p, &self.stop)?;
                    let dest = append(&stem, &format!(".{}", info.audio_ext()));
                    probes.insert(i, info);
                    dest
                }
                Mode::Copy | Mode::Video | Mode::Audio => {
                    append(&stem, &format!(".{}", Encoding::new(c, p, &hw).ext))
                }
                _ => stem,
            };
            if let Some(old) = claims.insert(key(&claim), i) {
                collisions.insert(i);
                if mode != Mode::Asr {
                    collisions.insert(old);
                }
            }
        }
        if c.flag("split.length").is_some()
            && c.flag("split.start").is_none()
            && matches!(mode, Mode::Copy | Mode::Video | Mode::Audio)
        {
            let re = regex_lite::Regex::new(r" \(part\.(?:[1-9][0-9]{0,2}|1000)\)(\.[^./]+)$")?;
            for (k, i) in &claims {
                if let Some(m) = re.captures(k)
                    && let Some(j) =
                        claims.get(&format!("{}{}", &k[..m.get(0).unwrap().start()], &m[1]))
                {
                    collisions.extend([*i, *j])
                }
            }
        }
        for (i, p) in files.iter().enumerate() {
            if self.check().is_err() {
                sum.left = files.len() - i;
                break;
            }
            let label = p.file_name().unwrap().to_string_lossy();
            let _ = self
                .tx
                .send(Event::File(i + 1, files.len(), label.to_string()));
            self.log(&format!("[{}/{}] {}", i + 1, files.len(), p.display()));
            let stem = base(c, p);
            let result = if collisions.contains(&i)
                && !matches!(mode, Mode::Video | Mode::Audio | Mode::Copy)
            {
                Err(anyhow::anyhow!(
                    "Совпадают имена выходов. Включите save_old_extension"
                ))
            } else {
                match mode {
                    Mode::Merge => self.merge(&merge),
                    Mode::Extract => self.extract(p, &stem, &probes[&i]),
                    Mode::Sheet | Mode::Frames => self.frames(p, &stem),
                    Mode::Asr => asr.as_ref().unwrap().file(&self, p, &stem),
                    _ => self.convert(p, &stem, &hw, remote.as_ref(), collisions.contains(&i)),
                }
            };
            if result.is_err() && self.check().is_err() {
                sum.left = files.len() - i;
                break;
            }
            let finished = result.is_ok();
            match result {
                Ok(None) => {
                    sum.skipped += 1;
                    self.log("Пропущено — готовый результат существует")
                }
                Ok(Some(paths)) => {
                    sum.ok += 1;
                    if !c.dry() {
                        sum.bytes_in += if mode == Mode::Merge {
                            merge.iter().map(|p| size(p)).sum()
                        } else {
                            size(p)
                        };
                        for path in &paths {
                            sum.bytes_out += if path.is_dir() {
                                fs::read_dir(path)?.flatten().map(|e| size(&e.path())).sum()
                            } else {
                                size(path)
                            };
                            self.log(&format!("Записано: {}", path.display()))
                        }
                        sum.results.extend(paths)
                    }
                }
                Err(e) => {
                    self.log(&format!("Ошибка: {e:#}"));
                    sum.failed += 1;
                    if self.fatal.get() {
                        sum.left = files.len() - i - 1;
                        break;
                    }
                }
            }
            let _ = self.tx.send(Event::Counts(sum.ok, sum.failed, sum.skipped));
            if finished {
                self.progress("Обработано", 100);
            }
        }
        sum.fallback = self.fallback.get();
        self.log(&format!(
            "{}   •   {}",
            sum.text(),
            clock(start.elapsed().as_secs())
        ));
        Ok(sum)
    }
    fn merge(&self, files: &[PathBuf]) -> Result<Option<Vec<PathBuf>>> {
        let dst = self.c.dest().join(files[0].file_name().unwrap());
        self.guard.check(&dst)?;
        if dst.exists() && !self.c.overwrite() {
            return Ok(None);
        }
        let mut stage = Stage::new(dst.parent().unwrap(), self.c.dry())?;
        let tmp = stage.add(&dst, self.c.overwrite());
        let mut list = tempfile::NamedTempFile::new()?;
        for p in files {
            writeln!(
                list,
                "file '{}'",
                string(p).replace('\\', "/").replace('\'', r"'\''")
            )?;
        }
        if self.c.dry() {
            self.log(
                &files
                    .iter()
                    .map(|p| string(p))
                    .collect::<Vec<_>>()
                    .join(" | "),
            )
        }
        ffmpeg(
            self,
            &args(&[
                "-loglevel",
                "error",
                "-strict",
                "-2",
                "-f",
                "concat",
                "-safe",
                "0",
                "-i",
                &string(list.path()),
                "-c",
                "copy",
                "-map",
                "0",
                &string(&tmp),
            ]),
            0.,
        )?;
        ensure!(
            self.c.dry() || verify(self, &tmp)?,
            "Склеенный файл не прошёл проверку"
        );
        stage.commit(self, || Ok(()))?;
        Ok(Some(vec![dst]))
    }
    fn extract(&self, p: &Path, stem: &Path, info: &Info) -> Result<Option<Vec<PathBuf>>> {
        let dst = append(stem, &format!(".{}", info.audio_ext()));
        self.guard.check(&dst)?;
        if dst.exists() && !self.c.overwrite() {
            return Ok(None);
        }
        let mut stage = Stage::new(dst.parent().unwrap(), self.c.dry())?;
        let tmp = stage.add(&dst, self.c.overwrite());
        ffmpeg(
            self,
            &args(&[
                "-xerror",
                "-strict",
                "-2",
                "-i",
                &string(p),
                "-map",
                "0:a:0",
                "-vn",
                "-c:a",
                "copy",
                &string(&tmp),
            ]),
            info.duration,
        )?;
        stage.commit(self, || Ok(()))?;
        Ok(Some(vec![dst]))
    }
    fn frames(&self, p: &Path, stem: &Path) -> Result<Option<Vec<PathBuf>>> {
        let c = &self.c;
        let sheet = c.mode() == Mode::Sheet;
        let dst = if sheet {
            append(stem, "_sheet.png")
        } else {
            stem.to_owned()
        };
        let name = stem.file_name().unwrap().to_string_lossy();
        let interval = c.get("options.frame_interval");
        let done = dst.join(".frames_complete");
        let partial = dst.join(".frames_partial");
        let mut previous = 0usize;
        if sheet {
            self.guard.check(&dst)?;
            if dst.exists() && !c.overwrite() {
                return Ok(None);
            }
        } else {
            ensure!(
                !dst.exists() || dst.is_dir() && !dst.is_symlink(),
                "Цель занята: {}",
                dst.display()
            );
            if done.is_file() {
                let expected = fs::read_to_string(&done)?;
                previous = expected
                    .split_whitespace()
                    .next()
                    .and_then(|n| n.parse().ok())
                    .unwrap_or(0);
                if !c.overwrite() {
                    let mut n = 0;
                    while dst.join(format!("{name}_{:05}.png", n + 1)).is_file() {
                        n += 1;
                    }
                    if n > 0
                        && (expected.trim().is_empty()
                            || expected.trim() == format!("{n} {interval}")
                            || interval == "1" && expected.trim() == n.to_string())
                    {
                        return Ok(None);
                    }
                }
            }
            ensure!(
                !dst.exists()
                    || done.is_file()
                    || partial.is_file()
                    || fs::read_dir(&dst)?.next().is_none(),
                "Занята папка кадров: {}",
                dst.display()
            );
        }
        let duration = Info::probe(c, p, &self.stop)?.duration;
        let mut stage = Stage::new(dst.parent().unwrap(), c.dry())?;
        if sheet {
            ensure!(duration > 0., "Неизвестна длительность видео");
            let n = c.get("options.contact_sheet").parse::<u32>()?;
            let cols = (n as f64).sqrt().ceil() as u32;
            let font = env::var("WINDIR")
                .unwrap_or_default()
                .replace('\\', "/")
                .replace(':', r"\:");
            let filter = format!(
                r"select='gte(t*{:.9},selected_n)',scale=256:144:force_original_aspect_ratio=decrease,pad=256:144:(ow-iw)/2:(oh-ih)/2,drawtext=fontfile='{font}/Fonts/arial.ttf':text='%{{pts\:hms}}':x=8:y=h-th-8:fontsize=16:fontcolor=white:box=1:boxcolor=black@0.7,tile={cols}x{}:nb_frames={n}",
                n as f64 / duration,
                n.div_ceil(cols)
            );
            let tmp = stage.add(&dst, c.overwrite());
            ffmpeg(
                self,
                &args(&[
                    "-i",
                    &string(p),
                    "-vf",
                    &filter,
                    "-frames:v",
                    "1",
                    "-update",
                    "1",
                    &string(&tmp),
                ]),
                duration,
            )?;
            stage.commit(self, || Ok(()))?;
        } else {
            let folder = if c.dry() { &dst } else { stage.dir() };
            let output = string(&folder.join(format!("{name}_"))).replace('%', "%%") + "%05d.png";
            ffmpeg(
                self,
                &args(&[
                    "-xerror",
                    "-strict",
                    "-2",
                    "-i",
                    &string(p),
                    "-vf",
                    &format!("fps=1/{interval}:start_time=0:round=up"),
                    &output,
                ]),
                duration,
            )?;
            if !c.dry() {
                let count = fs::read_dir(stage.dir())?.try_fold(0usize, |n, e| e.map(|_| n + 1))?;
                ensure!(count > 0, "Нет кадров");
                for i in 1..=count {
                    stage.add(&dst.join(format!("{name}_{i:05}.png")), true);
                }
                fs::create_dir_all(&dst)?;
                self.guard.check(&done)?;
                stage.commit(self, || {
                    atomic(&done, format!("{count} {interval}").as_bytes())
                })?;
                if previous > count {
                    let prefix = format!("{name}_");
                    for e in fs::read_dir(&dst)? {
                        let file = e?;
                        let filename = file.file_name();
                        if let Some(i) = filename
                            .to_str()
                            .and_then(|s| s.strip_prefix(&prefix))
                            .and_then(|s| s.strip_suffix(".png"))
                            .and_then(|s| s.parse::<usize>().ok())
                            && i > count
                            && i <= previous
                            && filename == format!("{name}_{i:05}.png").as_str()
                            && self.guard.check(&file.path()).is_ok()
                        {
                            fs::remove_file(file.path())?
                        }
                    }
                }
                if partial.is_file() {
                    self.guard.check(&partial)?;
                    fs::remove_file(partial)?
                }
            }
        }
        Ok(Some(vec![dst]))
    }
    fn convert(
        &self,
        p: &Path,
        stem: &Path,
        hw: &str,
        remote: Option<&Remote>,
        collision: bool,
    ) -> Result<Option<Vec<PathBuf>>> {
        let c = &self.c;
        let mut enc = Encoding::new(c, p, hw);
        let sub = if c.mode() == Mode::Video && c.flag("video.subtitles").is_some() {
            let found = Subtitle::find(p)?;
            if let Some(s) = &found {
                enc.signature += &format!(
                    "|sub={}:{:x}",
                    s.file.file_name().unwrap().to_string_lossy(),
                    Sha256::digest(fs::read(&s.file)?)
                )
            } else {
                self.log("Не найден однозначный файл субтитров SRT или VTT")
            }
            found
        } else {
            None
        };
        let manifest = Manifest::load(c, p, stem, &enc.signature)?;
        if manifest.complete && !c.overwrite() {
            return Ok(None);
        }
        ensure!(
            !collision,
            "Совпадают имена выходов. Включите save_old_extension"
        );
        // v22 keeps an existing decodable output even when settings changed.
        // Check before probing or uploading the source on thin clients.
        let first = if c.flag("split.start").map(seconds).transpose()?.unwrap_or(0) > 0 {
            append(stem, &format!(" (part.1).{}", enc.ext))
        } else {
            append(stem, &format!(".{}", enc.ext))
        };
        self.guard.check(&first)?;
        let existed = first.is_file();
        if !c.overwrite() && existed {
            if !c.ff.is_file() || verify(self, &first)? {
                return Ok(None);
            }
            self.log("Существующий файл повреждён. Замена после успешного кодирования");
        }
        let mut info = Info::probe(c, p, &self.stop)?;
        let mut upload = Upload::new(c, p, &manifest.upload, &enc.signature)?;
        let mut server = remote;
        if let Some(r) = server
            && info.duration <= 0.
            && c.flag("split.length").is_some()
            && !c.dry()
        {
            match r.send(self, p, &mut upload) {
                Ok(()) => info.duration = upload.duration,
                Err(e) => {
                    self.fallback(e)?;
                    server = None
                }
            }
        }
        if info.duration <= 0.
            && c.flag("split.length").is_some()
            && c.flag("split.start").is_none()
        {
            self.log("Длительность неизвестна, файл будет обработан целиком")
        }
        let clips = split(c, info.duration, &silences(self, p)?)?;
        let mut outputs = vec![];
        let mut staged = vec![];
        let mut stage = Stage::new(stem.parent().unwrap(), c.dry())?;
        for (i, clip) in clips.iter().enumerate() {
            let suffix = if clips.len() > 1 || clip.start != 0 {
                format!(" (part.{})", i + 1)
            } else {
                String::new()
            };
            let dst = append(stem, &format!("{suffix}.{}", enc.ext));
            self.guard.check(&dst)?;
            let replace = c.overwrite()
                || dst == first && existed
                || manifest.owned.iter().any(|o| key(o) == key(&dst));
            ensure!(replace || !dst.exists(), "Часть занята: {}", dst.display());
            staged.push(stage.add(&dst, replace));
            outputs.push(dst);
        }
        for (i, (clip, tmp)) in clips.iter().zip(&staged).enumerate() {
            self.check()?;
            self.progress(&format!("Часть {}/{}", i + 1, clips.len()), 0);
            if let Some(r) = server {
                match r.part(self, &mut upload, *clip, i + 1, sub.as_ref(), tmp) {
                    Ok(()) => continue,
                    Err(e) => self.fallback(e)?,
                }
            }
            enc.encode(self, p, &info, *clip, sub.as_ref(), tmp)?;
        }
        stage.commit(self, || manifest.save(p, &enc.signature, &outputs))?;
        if let Err(e) = manifest.clean(self, stem, &enc.ext, &outputs) {
            self.log(&format!("Не удалось очистить прежние результаты: {e:#}"))
        }
        Ok(Some(outputs))
    }
}
