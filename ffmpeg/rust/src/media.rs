use crate::{
    config::{Config, Mode, seconds, yes},
    process::{command, display_arg, execute},
    run::Work,
};
use anyhow::{Result, bail, ensure};
use regex_lite::Regex;
use std::{
    fs,
    path::{Path, PathBuf},
    sync::atomic::AtomicBool,
};
use tempfile::NamedTempFile;

pub fn string(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}
pub fn args(values: &[&str]) -> Vec<String> {
    values.iter().map(|s| s.to_string()).collect()
}
pub fn pair(dst: &mut Vec<String>, name: &str, val: &str) {
    dst.extend([name.to_string(), val.to_string()])
}
pub fn capture(
    bin: &Path,
    values: &[&str],
    timeout: u64,
    stop: &AtomicBool,
) -> Result<(i32, String)> {
    let mut text = String::new();
    let rc = execute(command(bin).args(values), stop, timeout, |_, s| {
        text.push_str(s);
        text.push('\n')
    })?;
    Ok((rc, text))
}
pub fn version(bin: &Path, stop: &AtomicBool) -> Result<String> {
    let (_, text) = capture(bin, &["-version"], 5, stop)?;
    Ok(Regex::new(r"ffmpeg version (\S+)")?
        .captures(&text)
        .ok_or_else(|| anyhow::anyhow!("Неизвестная версия ffmpeg"))?[1]
        .into())
}
pub fn gpu_encoder(c: &Config, stop: &AtomicBool) -> Result<String> {
    let (suffix, device) = match c.flag("gpu.hw_accel") {
        Some("intel") => ("qsv", "Intel QSV"),
        Some("nvidia") => ("nvenc", "NVIDIA NVENC"),
        _ => return Ok(String::new()),
    };
    let name = match c.flag("video.codec").unwrap_or("") {
        "" => return Ok(String::new()),
        "libx264" => format!("h264_{suffix}"),
        "libx265" => format!("hevc_{suffix}"),
        "libsvtav1" => format!("av1_{suffix}"),
        n if n.ends_with(&format!("_{suffix}")) => n.into(),
        _ => bail!("У выбранного кодека нет варианта {device}"),
    };
    let (_, list) = capture(&c.ff, &["-hide_banner", "-encoders"], 5, stop)?;
    ensure!(
        list.lines()
            .any(|l| l.split_whitespace().nth(1) == Some(&name)),
        "В сборке FFmpeg нет {name}"
    );
    let (rc, _) = capture(
        &c.ff,
        &[
            "-nostdin",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=size=1280x720:duration=0.1",
            "-c:v",
            &name,
            "-frames:v",
            "1",
            "-f",
            "null",
            "-",
        ],
        8,
        stop,
    )?;
    ensure!(rc == 0, "{device} недоступен для {name}");
    Ok(name)
}
#[derive(Default)]
pub struct Info {
    pub duration: f64,
    pub bitrate: Option<u32>,
    pub tracks: Vec<String>,
    pub subs: usize,
}
impl Info {
    pub fn parse(text: &str) -> Self {
        let duration = Regex::new(r"(?m)^ {0,2}Duration:\s+([0-9]+):([0-9]+):([0-9.]+)")
            .unwrap()
            .captures(text)
            .map_or(0., |m| {
                m[1].parse::<f64>().unwrap_or_default() * 3600.
                    + m[2].parse::<f64>().unwrap_or_default() * 60.
                    + m[3].parse::<f64>().unwrap_or_default()
            });
        let bitrate = [
            r"^ {0,4}Stream #[0-9]+:[0-9]+\S*: Video:.*?([0-9]+)\s*kb/s",
            r"^ {0,2}Duration:.*bitrate:\s+([0-9]+)\s*kb/s",
        ]
        .iter()
        .find_map(|r| {
            let pattern = Regex::new(r).unwrap();
            text.lines()
                .filter(|s| !s.contains("(attached pic)"))
                .find_map(|s| pattern.captures(s))?
                .get(1)?
                .as_str()
                .parse()
                .ok()
        });
        let audio = Regex::new(r"^ {0,4}Stream #[0-9]+:[0-9]+\S*: Audio: ").unwrap();
        let subtitle = Regex::new(r"^ {0,4}Stream #[0-9]+:[0-9]+\S*: Subtitle: ").unwrap();
        let tracks = text
            .lines()
            .filter(|s| audio.is_match(s))
            .map(|s| s.trim().to_owned())
            .collect();
        let subs = text.lines().filter(|s| subtitle.is_match(s)).count();
        Self {
            duration,
            bitrate,
            tracks,
            subs,
        }
    }
    pub fn probe(c: &Config, path: &Path, stop: &AtomicBool) -> Result<Self> {
        if c.remote() && !c.ff.is_file() {
            return Ok(Self::default());
        }
        let (_, text) = capture(
            &c.ff,
            &["-nostdin", "-hide_banner", "-i", &string(path)],
            15,
            stop,
        )?;
        Ok(Self::parse(&text))
    }
    pub fn audio_ext(&self) -> &'static str {
        match self
            .tracks
            .first()
            .and_then(|s| s.split_once("Audio: ")?.1.split_whitespace().next())
            .unwrap_or("")
            .trim_end_matches(',')
        {
            "aac" => "m4a",
            "mp3" => "mp3",
            "opus" => "opus",
            "vorbis" => "ogg",
            "flac" => "flac",
            v if v.starts_with("pcm_") => "wav",
            _ => "mka",
        }
    }
}

pub fn ffmpeg(w: &Work, values: &[String], duration: f64) -> Result<()> {
    let mut cmd = command(&w.c.ff);
    cmd.args([
        "-nostdin",
        "-hide_banner",
        "-nostats",
        "-progress",
        "pipe:1",
        "-y",
    ])
    .args(values);
    let display = std::iter::once(cmd.get_program())
        .chain(cmd.get_args())
        .map(|s| display_arg(&s.to_string_lossy()))
        .collect::<Vec<_>>()
        .join(" ");
    w.command(display);
    if w.c.dry() {
        return Ok(());
    }
    let mut errors = vec![];
    let mut failed = None;
    let mut previous = None;
    let rc = execute(&mut cmd, &w.stop, 0, |stderr, line| {
        if stderr {
            let s = line.to_ascii_lowercase();
            if [
                "partial file",
                "impossible to open",
                "error during demuxing",
                "corrupt input packet",
                "packet corrupt",
                "error demuxing",
            ]
            .iter()
            .any(|e| s.contains(e))
            {
                failed = Some(line.to_owned())
            }
            if errors.len() >= 8 {
                errors.remove(0);
            }
            errors.push(line.to_owned());
        } else if let Some(t) = line
            .strip_prefix("out_time_us=")
            .and_then(|v| v.parse::<u64>().ok())
            && duration > 0.
        {
            let pct = ((t as f64 / 10000.) / duration).min(99.) as u32;
            if previous.replace(pct) != Some(pct) {
                w.progress("FFmpeg", pct)
            }
        }
    })?;
    if let Some(e) = failed {
        bail!("{e}")
    }
    ensure!(rc == 0, "FFmpeg ({rc}) — {}", errors.join("\n"));
    Ok(())
}
pub fn verify(w: &Work, file: &Path) -> Result<bool> {
    let rc = execute(
        command(&w.c.ff)
            .args(["-nostdin", "-v", "error", "-i"])
            .arg(file)
            .args(["-f", "null", "-"]),
        &w.stop,
        0,
        |_, _| {},
    )?;
    Ok(rc == 0)
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Clip {
    pub start: u32,
    pub length: Option<u32>,
}

pub fn split(c: &Config, duration: f64, points: &[u32]) -> Result<Vec<Clip>> {
    let start = c.flag("split.start").map(seconds).transpose()?;
    let length = c.flag("split.length").map(seconds).transpose()?;
    let t = start.unwrap_or_default();
    ensure!(
        duration <= 0. || (t as f64) < duration,
        "Начало за пределами записи"
    );
    let Some(len) = length else {
        return Ok(vec![Clip {
            start: t,
            length: None,
        }]);
    };
    ensure!(len > 0, "Нулевая длина части");
    let silent = c.on("split.split_by_silence");
    let nearest = |nominal: u32, prev: u32| {
        if silent {
            points
                .iter()
                .copied()
                .filter(|&p| {
                    p > prev
                        && p.abs_diff(nominal) <= len / 2
                        && (duration == 0. || (p as f64) < duration)
                })
                .min_by_key(|p| p.abs_diff(nominal))
                .unwrap_or(nominal)
        } else {
            nominal
        }
    };
    if start.is_some() {
        return Ok(vec![Clip {
            start: t,
            length: Some(nearest(t + len, t) - t),
        }]);
    }
    if duration <= 0. {
        return Ok(vec![Clip {
            start: 0,
            length: None,
        }]);
    }
    let n = (duration / (len as f64)).ceil() as u32;
    ensure!(
        n <= 1000,
        "Требуется более 1000 частей. Увеличьте длительность."
    );
    let mut out = vec![];
    let mut prev = 0;
    for i in 1..n {
        let next = nearest(i * len, prev);
        out.push(Clip {
            start: prev,
            length: Some(next - prev),
        });
        prev = next;
    }
    out.push(Clip {
        start: prev,
        length: (!silent).then_some(len),
    });
    Ok(out)
}

pub fn silences(w: &Work, input: &Path) -> Result<Vec<u32>> {
    let mut points = vec![];
    if !w.c.on("split.split_by_silence") || w.c.flag("split.length").is_none() {
        return Ok(points);
    }
    w.progress("Поиск тишины", 0);
    let filter = format!(
        "silencedetect=n={}:d={}",
        w.c.get("split.silence_threshold"),
        w.c.get("split.silence_duration")
    );
    let mut start = None;
    let re = Regex::new(r"silence_(start|end):\s+(-?[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)")?;
    let rc = execute(
        command(&w.c.ff)
            .args(["-nostdin", "-nostats", "-i"])
            .arg(input)
            .args(["-af", &filter, "-f", "null", "-"]),
        &w.stop,
        0,
        |_, line| {
            if let Some(m) = re.captures(line)
                && let Ok(v) = m[2].parse::<f64>()
            {
                if &m[1] == "start" {
                    start = Some(v)
                } else if let Some(t) = start.take() {
                    points.push(((t + v) / 2.) as u32)
                }
            }
        },
    )?;
    ensure!(rc == 0, "Не удалось найти паузы");
    Ok(points)
}

pub struct Subtitle {
    pub file: PathBuf,
    pub lang: String,
}
impl Subtitle {
    pub fn find(input: &Path) -> Result<Option<Self>> {
        for ext in ["srt", "vtt"] {
            let file = input.with_extension(ext);
            if file.is_file() {
                return Ok(Some(Self {
                    file,
                    lang: "rus".into(),
                }));
            }
        }
        let re = Regex::new(&format!(
            r"(?i)^{}\.([a-z]{{2,3}})(?:-[a-z0-9]+)*\.(srt|vtt)$",
            regex_lite::escape(&input.file_stem().unwrap().to_string_lossy())
        ))?;
        let mut found = None;
        for entry in fs::read_dir(input.parent().unwrap())? {
            let entry = entry?;
            let name = entry.file_name();
            if let Some(m) = re.captures(&name.to_string_lossy())
                && entry.file_type()?.is_file()
            {
                if found.is_some() {
                    return Ok(None);
                }
                let code = m[1].to_lowercase();
                let lang = match code.as_str() {
                    "ru" => "rus",
                    "en" => "eng",
                    "kk" => "kaz",
                    "de" => "deu",
                    "fr" => "fra",
                    "uk" => "ukr",
                    "es" => "spa",
                    "it" => "ita",
                    "zh" => "zho",
                    "ja" => "jpn",
                    "pt" => "por",
                    "ko" => "kor",
                    s if s.len() == 3 => s,
                    _ => "und",
                };
                found = Some(Self {
                    file: entry.path(),
                    lang: lang.into(),
                });
            }
        }
        Ok(found)
    }
}

pub fn subtitle_window(text: &str, vtt: bool, clip: Clip, speed: f64) -> Result<String> {
    let stamp = r"(?:[0-9]+:)?[0-9]{2}:[0-9]{2}[.,][0-9]{3}";
    let timing = Regex::new(&format!(r"(?m)^({stamp}) --> ({stamp})"))?;
    let lower = clip.start as f64 * 1000.;
    let upper = clip
        .length
        .map_or(f64::INFINITY, |t| lower + t as f64 * 1000.);
    let parse = |s: &str| {
        let (time, ms) = s.rsplit_once([',', '.']).unwrap();
        time.split(':')
            .fold(0., |n, x| n * 60. + x.parse::<f64>().unwrap())
            * 1000.
            + ms.parse::<f64>().unwrap()
    };
    let fmt = |t: f64| {
        let ms = ((t - lower) / speed).round() as u64;
        format!(
            "{}{}{:03}",
            crate::config::clock(ms / 1000),
            if vtt { '.' } else { ',' },
            ms % 1000
        )
    };
    let mut cues = vec![];
    for block in
        Regex::new(r"\n\s*\n")?.split(&text.trim_start_matches('\u{feff}').replace('\r', ""))
    {
        if let Some(m) = timing.captures(block) {
            let (a, b) = (parse(&m[1]), parse(&m[2]));
            if a < upper && b > lower {
                cues.push(block.replacen(
                    &m[0],
                    &format!("{} --> {}", fmt(a.max(lower)), fmt(b.min(upper))),
                    1,
                ))
            }
        } else if vtt && !block.is_empty() {
            cues.push(block.to_owned())
        }
    }
    Ok(cues.join("\n\n") + "\n")
}

pub struct Encoding {
    pub ext: String,
    pub mux_sub: &'static str,
    pub gpu: Vec<String>,
    pub video: Vec<String>,
    pub audio: Vec<String>,
    pub vf: Vec<String>,
    pub af: Vec<String>,
    pub signature: String,
}
pub fn audio_format(c: &Config) -> (&'static str, &'static str) {
    match c.flag("audio.codec").unwrap_or("") {
        "aac" => ("m4a", "aac"),
        "libopus" | "opus" => ("opus", "libopus"),
        "flac" => ("flac", "flac"),
        "libvorbis" | "vorbis" => ("ogg", "libvorbis"),
        _ => ("mp3", "libmp3lame"),
    }
}

impl Encoding {
    pub fn new(c: &Config, input: &Path, hw: &str) -> Self {
        let audio_only = c.mode() == Mode::Audio;
        let (aext, acodec) = audio_format(c);
        let format = if audio_only { aext } else { c.container() };
        let ext = if c.mode() == Mode::Copy {
            input.extension().unwrap().to_string_lossy().into_owned()
        } else {
            format.into()
        };
        let mux_sub = match format {
            "mkv" => "srt",
            "webm" => "webvtt",
            _ => "mov_text",
        };
        let mut audio = vec![];
        if let Some(codec) = if audio_only {
            Some(acodec)
        } else {
            c.flag("audio.codec")
        } {
            pair(&mut audio, "-c:a", codec)
        }
        for (key, arg, suffix) in [
            ("audio.channels", "-ac", ""),
            ("audio.bitrate", "-b:a", "k"),
            ("audio.sampling_rate", "-ar", ""),
        ] {
            if let Some(v) = c.flag(key) {
                pair(&mut audio, arg, &format!("{v}{suffix}"))
            }
        }
        let mut video = vec![];
        let mut gpu = vec![];
        let mut vf = vec![];
        let mut af = vec![];
        let speed = c.flag("speed.playback_speed").filter(|&s| s != "1.0");
        if audio_only {
            video.push("-vn".into())
        } else {
            pair(
                &mut video,
                "-f",
                match format {
                    "mkv" => "matroska",
                    "ts" => "mpegts",
                    s => s,
                },
            );
            let codec = if hw.is_empty() {
                c.flag("video.codec").unwrap_or("")
            } else {
                hw
            };
            if !codec.is_empty() {
                pair(&mut video, "-c:v", codec)
            }
            if let Some(fps) = c.flag("video.framerate") {
                pair(&mut video, "-r", fps)
            }
            if !hw.is_empty() {
                let driver = if hw.ends_with("_nvenc") {
                    "cuda"
                } else {
                    "qsv"
                };
                gpu = args(&["-hwaccel", driver, "-hwaccel_output_format", driver]);
                if let Some(preset) = c.flag("gpu.preset") {
                    pair(&mut video, "-preset", preset)
                }
                if driver == "cuda" {
                    if let Some(v) = c.flag("gpu.tune") {
                        pair(&mut video, "-tune", v)
                    }
                    if let Some(v) = c.flag("gpu.rc") {
                        pair(&mut video, "-rc", v)
                    }
                }
            }
            if let Some(q) = c.flag("video.quality") {
                if codec.ends_with("_amf") {
                    video.extend(args(&["-rc", "cqp", "-qp_i", q, "-qp_p", q, "-qp_b", q]))
                } else {
                    pair(
                        &mut video,
                        if codec.ends_with("_nvenc") {
                            "-cq"
                        } else if codec.ends_with("_qsv") {
                            "-global_quality"
                        } else {
                            "-crf"
                        },
                        q,
                    )
                }
            }
            if !hw.is_empty()
                && (c.flag("video.rotation").is_some()
                    || c.keep() && c.flag("video.resolution").is_some())
            {
                vf = args(&["hwdownload", "format=nv12"])
            }
            if let Some(r) = c.flag("video.rotation") {
                vf.push(format!("transpose={r}"))
            }
            if let Some((w, h)) = c.flag("video.resolution").and_then(|v| v.split_once('x')) {
                if c.keep() {
                    vf.push(format!(r"scale=trunc(min({w}\,{h}*dar)/2)*2:trunc(min({h}\,{w}/dar)/2)*2,setsar=1,pad={w}:{h}:(ow-iw)/2:(oh-ih)/2"))
                } else {
                    let backend = if hw.is_empty() || !vf.is_empty() {
                        ""
                    } else if hw.ends_with("_qsv") {
                        "_qsv"
                    } else {
                        "_cuda"
                    };
                    vf.push(format!("scale{backend}={w}:{h},setsar=1"))
                }
            }
            if let Some(s) = speed {
                vf.push(format!("setpts=PTS/{s}"))
            }
        }
        if speed.is_some() {
            let mut left = c.speed();
            while left > 2. {
                af.push("atempo=2.0".into());
                left /= 2.
            }
            while left < 0.5 {
                af.push("atempo=0.5".into());
                left *= 2.
            }
            af.push(format!("atempo={left}"))
        }
        match c.flag("audio.normalize") {
            Some("loudnorm") => af.push("loudnorm=I=-16:TP=-1.5:LRA=11".into()),
            Some("dynaudnorm") => af.push("dynaudnorm".into()),
            _ => (),
        }
        let flag = |k| {
            format!(
                ":{}:{}",
                if c.flag(k).is_some() { "+" } else { "-" },
                c.val(k).replace(':', "-")
            )
        };
        let silent = c.flag("split.length").is_some() && c.on("split.split_by_silence");
        let mut signature = [
            video.join(" "),
            audio.join(" "),
            vf.join(","),
            af.join(","),
            format.into(),
            mux_sub.into(),
            flag("video.subtitles"),
            c.get("other.subtitles_style").into(),
            flag("split.start"),
            flag("split.length"),
            yes(silent).into(),
            flag("video.bitrate"),
        ]
        .join("|");
        if silent {
            signature += &format!(
                "|sil={},{}",
                c.get("split.silence_threshold"),
                c.get("split.silence_duration")
            )
        }
        signature += &format!("|fmt={ext}|copy={}", yes(c.mode() == Mode::Copy));
        if c.mode() == Mode::Video && c.get("audio.tracks") != "auto" {
            signature += &format!("|tracks={}", c.get("audio.tracks"))
        }
        Self {
            ext,
            mux_sub,
            gpu,
            video,
            audio,
            vf,
            af,
            signature,
        }
    }
    pub fn encode(
        &self,
        w: &Work,
        input: &Path,
        info: &Info,
        clip: Clip,
        sub: Option<&Subtitle>,
        target: &Path,
    ) -> Result<()> {
        let c = &w.c;
        let speed = c.speed();
        let mut a = args(&["-xerror", "-strict", "-2"]);
        a.extend(self.gpu.clone());
        let burn = sub.is_some() && c.flag("video.subtitles") == Some("burn");
        if clip.start > 0 && !burn {
            pair(&mut a, "-ss", &clip.start.to_string())
        }
        pair(&mut a, "-i", &string(input));
        let mut vf = self.vf.clone();
        let mut temp: Option<NamedTempFile> = None;
        if let Some(s) = sub {
            if burn {
                let pts = vf
                    .last()
                    .is_some_and(|s| s.starts_with("setpts="))
                    .then(|| vf.pop().unwrap());
                if !self.gpu.is_empty() && !vf.iter().any(|f| f == "hwdownload") {
                    vf.extend(args(&["hwdownload", "format=nv12"]))
                }
                let escaped = string(&s.file)
                    .replace('\\', "/")
                    .replace('\'', r"\'\''")
                    .replace(':', r"\:");
                let mut f = format!("subtitles='{escaped}'");
                let style = c.get("other.subtitles_style");
                if !style.is_empty() {
                    f += &format!(
                        ":force_style='{}'",
                        style
                            .replace('\\', r"\\")
                            .replace('\'', r"\'\''")
                            .replace(':', r"\:")
                    )
                }
                vf.push(f);
                if let Some(pts) = pts {
                    vf.push(pts)
                }
            } else {
                let mut file = string(&s.file);
                if !c.dry() && (clip.start > 0 || clip.length.is_some() || speed != 1.) {
                    let vtt = file.to_ascii_lowercase().ends_with(".vtt");
                    let window = subtitle_window(&fs::read_to_string(&s.file)?, vtt, clip, speed)?;
                    let f = NamedTempFile::new()?;
                    fs::write(f.path(), window)?;
                    file = string(f.path());
                    temp = Some(f);
                    pair(&mut a, "-f", if vtt { "webvtt" } else { "srt" });
                }
                pair(&mut a, "-i", &file);
            }
        }
        if c.mode() == Mode::Copy {
            a.extend(args(&["-c", "copy", "-map", "0"]))
        } else {
            a.extend(self.video.clone());
            if c.mode() == Mode::Video
                && c.flag("video.quality").is_none()
                && let Some(rate) = c.flag("video.bitrate")
            {
                let cap = rate.parse::<u32>()?.min(info.bitrate.unwrap_or(u32::MAX));
                pair(&mut a, "-b:v", &format!("{cap}k"));
            }
            a.extend(self.audio.clone());
            pair(&mut a, "-map_metadata", "0");
            let tracks = c.get("audio.tracks");
            if c.mode() == Mode::Video && tracks != "auto" {
                pair(&mut a, "-map", "0:v:0?");
                let map = if tracks == "all" {
                    "0:a?".to_owned()
                } else {
                    format!("0:a:{}", tracks.parse::<usize>()? - 1)
                };
                pair(&mut a, "-map", &map);
            }
            if let Some(s) = sub
                && !burn
            {
                let index = if tracks == "auto" {
                    pair(&mut a, "-map", "0");
                    info.subs
                } else {
                    0
                };
                pair(&mut a, "-map", "1");
                pair(&mut a, "-c:s", self.mux_sub);
                pair(
                    &mut a,
                    &format!("-metadata:s:s:{index}"),
                    &format!("language={}", s.lang),
                );
            }
            if !vf.is_empty() {
                pair(&mut a, "-vf", &vf.join(","))
            }
            if !self.af.is_empty() {
                pair(&mut a, "-af", &self.af.join(","))
            }
        }
        pair(&mut a, "-threads", c.threads());
        if clip.start > 0 && burn {
            pair(&mut a, "-ss", &format!("{:.9}", clip.start as f64 / speed))
        }
        if let Some(len) = clip.length {
            pair(&mut a, "-t", &format!("{:.9}", len as f64 / speed))
        }
        a.extend(args(&["-abort_on", "empty_output", &string(target)]));
        let result = ffmpeg(
            w,
            &a,
            clip.length
                .map_or(info.duration - clip.start as f64, f64::from)
                / speed,
        );
        drop(temp);
        result
    }
}
