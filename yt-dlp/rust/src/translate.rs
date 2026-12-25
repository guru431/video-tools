use crate::{
    config::*,
    jobs::*,
    process::{command, execute},
    tools::*,
};
use anyhow::{Context, Result, bail, ensure};
use regex_lite::Regex;
use std::{
    fs,
    path::{Path, PathBuf},
    sync::{atomic::AtomicBool, mpsc},
};
use windows_sys::Win32::Storage::FileSystem::MoveFileW;

fn iso(lang: &str) -> &str {
    match lang.to_ascii_lowercase().as_str() {
        "ru" => "rus",
        "en" => "eng",
        "kk" => "kaz",
        "de" => "deu",
        "fr" => "fra",
        "es" => "spa",
        "it" => "ita",
        "pt" => "por",
        "pl" => "pol",
        "uk" => "ukr",
        "tr" => "tur",
        "ja" => "jpn",
        "ko" => "kor",
        "zh" => "zho",
        "ar" => "ara",
        "be" => "bel",
        "uz" => "uzb",
        "az" => "aze",
        _ => lang,
    }
}
fn filter([a, b]: [f64; 2], original: bool) -> String {
    if !original {
        return format!("[1:a]volume={b}");
    }
    format!(
        "[0:a]volume={a}[a0];[1:a]volume={b}[a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0"
    )
}

#[derive(Clone)]
pub struct Mix {
    pub ffmpeg: PathBuf,
    pub video: PathBuf,
    pub voice: PathBuf,
    pub wav: PathBuf,
    pub levels: [f64; 2],
    pub original: bool,
}

impl Mix {
    pub fn preview(&self, levels: [f64; 2], stop: &AtomicBool) -> Result<()> {
        let mut info = String::new();
        let mut detect = command(&self.ffmpeg);
        detect
            .args(["-nostdin", "-hide_banner", "-i"])
            .arg(&self.voice)
            .args([
                "-af",
                "silencedetect=n=-40dB:d=0.25",
                "-t",
                "90",
                "-f",
                "null",
                "-",
            ]);
        execute(&mut detect, stop, 30, |_, s| {
            info.push_str(s);
            info.push('\n');
        })?;
        let silence =
            Regex::new(r"(?s)silence_start: 0(?:\.0+)?\s.*?silence_end: ([0-9.]+)").unwrap();
        let offset = silence
            .captures(&info)
            .and_then(|m| m[1].parse::<f64>().ok())
            .map_or(0., |s| (s - 0.25).max(0.))
            .to_string();
        let mut preview = command(&self.ffmpeg);
        preview
            .args(["-nostdin", "-v", "error", "-y", "-ss", &offset, "-i"])
            .arg(&self.video)
            .args(["-ss", &offset, "-i"])
            .arg(&self.voice)
            .args([
                "-filter_complex",
                &filter(levels, self.original),
                "-vn",
                "-t",
                "10",
                "-ac",
                "2",
                "-c:a",
                "pcm_s16le",
            ])
            .arg(&self.wav);
        ensure!(
            execute(&mut preview, stop, 60, |_, _| {})? == 0 && nonempty(&self.wav),
            "Не удалось создать отрывок."
        );
        Ok(())
    }
}

fn one_track(dir: &Path) -> Result<PathBuf> {
    let mut tracks = Vec::new();
    for file in fs::read_dir(dir)? {
        let file = file?;
        if file.file_type()?.is_file() && extension(&file.path()) == "mp3" {
            tracks.push(file.path())
        }
    }
    ensure!(
        tracks.len() <= 1,
        "Найдено несколько mp3 ({}) — перевод пропущен.",
        tracks.len()
    );
    tracks
        .pop()
        .filter(|p| nonempty(p))
        .context("Переводчик не создал MP3")
}

pub fn run(job: &Job, video: &Path, url: &str) -> Result<Option<PathBuf>> {
    let s = &job.s;
    let temp = tempfile::Builder::new()
        .prefix("yt-dlp-translate-")
        .tempdir()?;
    job.log("Получение AI-перевода...", CYAN);
    let mut vot = job.net_command(VOT);
    // Compatibility with v22's client and its self-signed translation endpoint.
    // Scope the exception strictly to this process.
    job.log(
        "WARN: TLS-проверка отключена для AI-перевода (vot-cli-live) — риск MITM.",
        YELLOW,
    );
    vot.env("NODE_TLS_REJECT_UNAUTHORIZED", "0")
        .arg(format!("--output={}", temp.path().display()))
        .arg(format!("--voice-style={}", VOICES[s.voice]))
        .arg(format!("--reslang={}", LANGS[s.lang]))
        .arg(url);
    let code = execute(&mut vot, &job.stop, s.timeout, |_, _| {})?;
    ensure!(code == 0, "vot-cli-live завершился с кодом {code}");
    let voice = one_track(temp.path())?;
    merge(job, video, &voice)
}

pub fn merge(job: &Job, video: &Path, voice: &Path) -> Result<Option<PathBuf>> {
    let tools = &job.tools.paths;
    let s = &job.s;
    let dir = tempfile::Builder::new()
        .prefix(".yt-")
        .tempdir_in(video.parent().context("Нет папки видео")?)?;
    let out = dir
        .path()
        .join("result")
        .with_extension(video.extension().context("Нет расширения")?);
    let mode = MODES[s.mode];
    job.log(format!("Мерж аудиодорожек ({mode})..."), CYAN);
    let mut cmd = command(&tools[FFMPEG]);
    cmd.args(["-nostdin", "-xerror", "-v", "error", "-y", "-i"])
        .arg(video)
        .arg("-i")
        .arg(voice);
    let mut track = 0;
    let mut mapping = "1:a";
    if mode == "dual_track" {
        let mut probe = command(&tools[PROBE]);
        probe
            .args([
                "-v",
                "error",
                "-select_streams",
                "a",
                "-show_entries",
                "stream=index",
                "-of",
                "csv=p=0",
            ])
            .arg(video);
        if !matches!(
            execute(&mut probe, &job.stop, 30, |err, _| if !err {
                track += 1
            }),
            Ok(0)
        ) {
            track = 1;
            job.log(
                "ffprobe не смог определить число дорожек. Использую 1.",
                YELLOW,
            );
        }
    } else if mode == "mix" {
        let mut probe = command(&tools[FFMPEG]);
        probe.args(["-nostdin", "-hide_banner", "-i"]).arg(video);
        let audio = Regex::new(r"^ {0,4}Stream #[0-9]+:[0-9]+\S*: Audio: ")?;
        let mut original = false;
        execute(&mut probe, &job.stop, 30, |_, s| {
            original |= audio.is_match(s)
        })?;
        if !original {
            job.log("В видео нет звука. Использую только перевод.", YELLOW);
        }
        let (tx, rx) = mpsc::channel();
        job.send(Event::Mix(
            Mix {
                original,
                ffmpeg: tools[FFMPEG].clone(),
                video: video.into(),
                voice: voice.into(),
                wav: dir.path().join("preview.wav"),
                levels: s.levels,
            },
            tx,
        ));
        let levels = rx
            .recv()?
            .context("Сведение отменено, оригинал сохранён.")?;
        cmd.args([
            "-filter_complex",
            &format!("{}[aout]", filter(levels, original)),
        ]);
        mapping = "[aout]";
    }
    cmd.args(["-map", "0:v"]);
    if mode == "dual_track" {
        cmd.args(["-map", "0:a?"]);
    }
    cmd.args([
        "-map", mapping, "-map", "0:s?", "-map", "0:t?", "-c:v", "copy", "-c:s", "copy", "-c:t",
        "copy",
    ]);
    let codec = if extension(video) == "webm" {
        "libopus"
    } else {
        "aac"
    };
    if mode == "dual_track" {
        cmd.args([
            "-c:a",
            "copy",
            &format!("-c:a:{track}"),
            codec,
            &format!("-b:a:{track}"),
            "192k",
            "-disposition:a:0",
            "default",
        ]);
        if track > 0 {
            cmd.args([
                "-metadata:s:a:0",
                &format!("language={}", iso(&s.orig_lang)),
                "-metadata:s:a:0",
                "title=Original",
                "-metadata:s:a:0",
                "handler_name=Original",
            ]);
        }
    } else {
        cmd.args(["-c:a", codec, "-b:a", "192k"]);
    }
    let tag = format!("-metadata:s:a:{track}");
    cmd.args([
        tag.as_str(),
        &format!("language={}", iso(LANGS[s.lang])),
        &tag,
        "title=AI Translation",
        &tag,
        "handler_name=AI Translation",
    ])
    .arg(&out);
    let mut error = String::new();
    let code = execute(&mut cmd, &job.stop, 0, |err, line| {
        if err {
            error = line.into()
        }
    })?;
    ensure!(
        code == 0 && nonempty(&out) && !job.stopped(),
        "Ошибка мержа аудиодорожек, оригинал сохранён. {error}"
    );
    let kept = if s.keep_original {
        let dest = video.with_file_name(format!(
            "{}_translated.{}",
            video.file_stem().unwrap().to_string_lossy(),
            video.extension().unwrap().to_string_lossy()
        ));
        // MoveFileW never overwrites a previous translation.
        if unsafe {
            MoveFileW(
                crate::wide(&out.to_string_lossy()).as_ptr(),
                crate::wide(&dest.to_string_lossy()).as_ptr(),
            )
        } == 0
        {
            bail!(
                "Не удалось сохранить перевод: {}",
                std::io::Error::last_os_error()
            )
        }
        job.log(
            format!("Оригинал: {}\nПеревод: {}", video.display(), dest.display()),
            GREEN,
        );
        Some(dest)
    } else {
        fs::rename(&out, video).context("Не удалось заменить оригинал переведённым файлом")?;
        None
    };
    job.log("Перевод добавлен!", GREEN);
    Ok(kept)
}
