use crate::{
    config::*,
    jobs::*,
    plan::Plan,
    process::{command, display_arg, execute},
    tools::*,
    translate,
};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::{Arc, mpsc},
    thread,
    time::Duration,
};

fn tools(base: &Path) -> Tools {
    Tools::resolve(base.into(), std::ffi::OsStr::new(""))
}

#[test]
fn each_tool_can_be_replaced_locally_or_supplied_on_path() {
    let tmp = tempfile::tempdir().unwrap();
    let app = tmp.path().join("app");
    let bin = tmp.path().join("external tools");
    fs::create_dir(&app).unwrap();
    fs::create_dir(&bin).unwrap();
    let path = std::env::join_paths([Path::new("."), bin.as_path()]).unwrap();
    let lookup = || Tools::resolve(app.clone(), &path);
    assert!(lookup().preflight(false, false).is_err());
    fs::write(bin.join(NAMES[DLP]), "external").unwrap();
    assert_eq!(lookup().paths[DLP], bin.join(NAMES[DLP]));
    assert!(lookup().preflight(false, false).is_ok());
    assert!(lookup().preflight(false, true).is_ok());
    assert!(lookup().preflight(true, true).is_err());

    for name in NAMES {
        fs::write(bin.join(name), "external").unwrap();
        fs::write(app.join(name), "local").unwrap();
    }
    let selected = lookup();
    assert_eq!(selected.paths, NAMES.map(|name| app.join(name)));
    assert!(selected.preflight(true, true).is_ok());
    fs::write(app.join(NAMES[DLP]), "new version").unwrap();
    assert_eq!(
        fs::read_to_string(&lookup().paths[DLP]).unwrap(),
        "new version"
    );
    fs::remove_file(app.join(NAMES[PROBE])).unwrap();
    assert_eq!(lookup().paths[PROBE], bin.join(NAMES[PROBE]));
}
fn item(url: &str) -> Item {
    Item::parse(url, 0, || true).unwrap()
}
fn arg<'a>(plan: &'a Plan, name: &str) -> &'a str {
    &plan.args[plan.args.iter().position(|v| v == name).unwrap() + 1]
}

#[test]
fn config_uses_first_key_and_reports_invalid_values_without_proxy_details() {
    let (s, warnings) = Settings::parse(
        Path::new("base"),
        "\u{feff}[OUTPUT]\nBASE_DIR = 'под # папкой' # comment\nbase_dir=wrong\n[download]\ndefault_quality=1440\ncontinue_on_error=-\n[translation]\nmode=bogus\nkeep_original=YES\n[proxy]\nurl=broken-private-value\n[cookies]\nbrowser=opera",
    );
    assert_eq!(s.folder, Path::new("base").join("под # папкой"));
    assert_eq!(s.quality, 5);
    assert!(!s.continue_on_error && s.keep_original);
    assert_eq!(s.browser, "opera");
    assert_eq!(warnings.len(), 2);
    assert!(!warnings.join("").contains("broken-private-value"));
    assert_eq!(s.proxy.url(), None);
}

#[test]
fn config_expands_home_and_preserves_mix_levels() {
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(std::env::home_dir)
        .unwrap();
    let (s, _) = Settings::parse(
        Path::new("base"),
        "[output]\nbase_dir=~/Видео\n[cookies]\nfile=~/cookies.txt\n[download]\narchive_file=~/archive.txt\n[translation]\noriginal_volume=150",
    );
    assert_eq!(s.folder, home.join("Видео"));
    assert_eq!(Path::new(&s.cookie_file), home.join("cookies.txt"));
    assert_eq!(Path::new(&s.archive), home.join("archive.txt"));
    assert_eq!(s.levels, [150., 1.]);
}

#[test]
fn proxy_roundtrip_and_arguments_are_separate() {
    let proxy = Proxy {
        kind: "socks5h".into(),
        host: "[::1]".into(),
        port: "9050".into(),
        user: "a@b".into(),
        pass: "c:d%".into(),
    };
    let url = proxy.url().unwrap();
    assert!(url.contains("a%40b:c%3Ad%25"));
    let config = format!(
        "[proxy]\nurl={url}\n[network]\nspeed_profile=careful\nlimit_rate=1M\n[cookies]\nmethod=browser\nbrowser=opera"
    );
    let tmp = tempfile::tempdir().unwrap();
    let t = tools(tmp.path());
    let (s, w) = Settings::parse(tmp.path(), &config);
    assert!(w.is_empty());
    assert_eq!(s.proxy.user, "a@b");
    assert_eq!(s.proxy.pass, "c:d%");
    assert_eq!(s.proxy.kind, "socks5h");
    assert_eq!(s.proxy.address(), "[::1]:9050");
    assert_eq!(s.proxy.url().unwrap(), url);
    let p = Plan::new(
        &t,
        &s,
        &item("https://example.org/a?x=1&b=2"),
        false,
        tmp.path(),
    )
    .unwrap();
    assert_eq!(arg(&p, "--cookies-from-browser"), "opera");
    assert_eq!(arg(&p, "--concurrent-fragments"), "1");
    assert_eq!(arg(&p, "--retry-sleep"), "5");
    assert_eq!(arg(&p, "--limit-rate"), "1M");
    assert_eq!(arg(&p, "--encoding"), "utf-8");
    assert!(!p.args.join(" ").contains("c%3A"));
    assert_eq!(p.args[p.args.len() - 2], "--");
    assert_eq!(display_arg("a b\\"), "\"a b\\\\\"");
}

#[test]
fn urls_playlists_and_ranges() {
    assert!(Item::parse("--output=anything", 0, || false).is_none());
    assert!(Item::parse("https://x/ a", 0, || false).is_none());
    let mixed = "https://youtu.be/AbC?list=xyz";
    assert!(!Item::parse(mixed, 0, || false).unwrap().list);
    assert!(item(mixed).list);
    assert_eq!(
        item("https://youtube.com.example.org/?url=youtube.com").platform,
        "Video"
    );
    assert_eq!(
        item("https://m.youtube.com/watch?v=abc").platform,
        "YouTube"
    );
    let (mut s, _) = Settings::parse(Path::new("."), "[trim]\nstart=+1:00.5\nend=+60.4");
    assert_eq!(s.invalid_range(false), Some(3));
    s.times[1] = "1:02".into();
    s.first = "200".into();
    assert_eq!(s.invalid_range(true), None);
    s.last = "10".into();
    assert_eq!(s.invalid_range(false), None);
    assert_eq!(s.invalid_range(true), Some(1));
    s.first = "01".into();
    assert_eq!(s.invalid_range(true), Some(0));
    s.times[0] = "::".into();
    assert_eq!(s.invalid_range(false), Some(2));
}

#[test]
fn all_video_and_audio_selectors_match_the_source_presets() {
    let tmp = tempfile::tempdir().unwrap();
    let tools = tools(tmp.path());
    let (mut s, warnings) = Settings::parse(tmp.path(), include_str!("../../config.ini.example"));
    assert!(warnings.is_empty(), "{warnings:?}");
    let yt = item("https://youtu.be/abc");
    for (format, row) in PRESETS.iter().enumerate() {
        s.format = format;
        for (q, selector) in row.iter().enumerate() {
            s.quality = q;
            let p = Plan::new(&tools, &s, &yt, true, tmp.path()).unwrap();
            assert_eq!(
                arg(&p, "-f"),
                if format == 0 { PRESETS[1][q] } else { selector }
            );
            assert!(!p.args.iter().any(|a| a == "--download-archive"));
        }
    }
    s.format = 0;
    let p = Plan::new(
        &tools,
        &s,
        &item("https://vimeo.com/123"),
        false,
        tmp.path(),
    )
    .unwrap();
    assert_eq!(arg(&p, "-f"), "best[height<=2160]/best");
}

#[test]
fn variant_names_and_archive_follow_audio_and_cuts() {
    let tmp = tempfile::tempdir().unwrap();
    let tools = tools(tmp.path());
    let (mut s, _) = Settings::parse(
        tmp.path(),
        "[download]\ndefault_quality=audio\naudio_format=opus\n[translation]\nenabled=true\n[subtitles]\ndownload_with_video=embed\n[trim]\nstart=+0:01\nend=+5\nforce_keyframes=true",
    );
    let yt = item("https://youtu.be/abc");
    let p = Plan::new(&tools, &s, &yt, false, tmp.path()).unwrap();
    assert!(arg(&p, "-o").ends_with("-audio-opus-0_01-5.%(ext)s"));
    assert_eq!(arg(&p, "--download-sections"), "*0:01-5");
    assert_eq!(arg(&p, "--audio-format"), "opus");
    assert!(
        p.archive
            .as_ref()
            .unwrap()
            .ends_with("download_archive.txt-audio-opus-0_01-5")
    );
    assert!(p.args.iter().any(|v| v == "--force-keyframes-at-cuts"));
    assert!(!p.translate && !p.args.iter().any(|v| v == "--embed-subs"));
    s.quality = 3;
    s.trim = [false, false];
    s.sponsor = 2;
    let p = Plan::new(&tools, &s, &yt, false, tmp.path()).unwrap();
    assert!(!p.translate && p.args.iter().any(|a| a == "--embed-subs"));
    s.sponsor = 0;
    let p = Plan::new(&tools, &s, &yt, false, tmp.path()).unwrap();
    assert!(p.translate);
    assert_eq!(Path::new(arg(&p, "--download-archive")), p.staged);
}

#[test]
fn playlist_and_subtitle_only_arguments() {
    let tmp = tempfile::tempdir().unwrap();
    let tools = tools(tmp.path());
    let (mut s, _) = Settings::parse(
        tmp.path(),
        "[translation]\nenabled=yes\n[subtitles]\nformat=srt",
    );
    s.first = "2".into();
    s.last = "8".into();
    s.quality = 8;
    let p = Plan::new(
        &tools,
        &s,
        &item("https://youtu.be/id?list=abc"),
        false,
        tmp.path(),
    )
    .unwrap();
    assert_eq!(arg(&p, "--playlist-start"), "2");
    assert_eq!(arg(&p, "--playlist-end"), "8");
    assert_eq!(arg(&p, "--sub-langs"), "en");
    assert_eq!(arg(&p, "--sub-format"), "srt");
    assert!(arg(&p, "--print-to-file").starts_with("before_dl:"));
    assert!(p.args.iter().any(|a| a == "--yes-playlist"));
    assert!(!p.translate && p.archive.is_none());
}

#[test]
#[ignore = "uses real ffmpeg and ffprobe from VIDEO_TEST_FFMPEG_DIR"]
fn real_mix_preview_and_tracks() {
    let bin =
        PathBuf::from(std::env::var_os("VIDEO_TEST_FFMPEG_DIR").expect("VIDEO_TEST_FFMPEG_DIR"));
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    let video = dir.join("тест [1].mp4");
    let voice = dir.join("voice.mp3");
    let mut tools = tools(&bin);
    tools.base = dir.into();
    let fixture = |args: &[&str], path: &Path| {
        let mut cmd = command(&tools.paths[FFMPEG]);
        cmd.args(["-nostdin", "-v", "error"]).args(args).arg(path);
        let code = execute(&mut cmd, &Default::default(), 15, |_, line| {
            eprintln!("{line}")
        })
        .unwrap();
        assert_eq!(code, 0);
    };
    fixture(
        &[
            "-f",
            "lavfi",
            "-i",
            "color=size=64x64:duration=14",
            "-f",
            "lavfi",
            "-i",
            "sine=duration=14",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
        ],
        &video,
    );
    fixture(
        &[
            "-f",
            "lavfi",
            "-i",
            "sine=duration=13",
            "-af",
            "adelay=1000:all=1",
        ],
        &voice,
    );
    let webm = dir.join("audio.webm");
    fixture(
        &["-f", "lavfi", "-i", "sine=duration=1", "-c:a", "libopus"],
        &webm,
    );
    assert!(audio_only_webm(
        &tools.paths[PROBE],
        &webm,
        &Default::default()
    ));
    assert!(!audio_only_webm(
        &tools.paths[PROBE],
        &video,
        &Default::default()
    ));
    let preview = translate::Mix {
        original: true,
        ffmpeg: tools.paths[FFMPEG].clone(),
        video: video.clone(),
        voice: voice.clone(),
        wav: dir.join("preview.wav"),
        levels: [0.3, 1.],
    };
    preview
        .preview(preview.levels, &Default::default())
        .unwrap();
    let probe = |p: &Path| {
        let mut cmd = command(&tools.paths[PROBE]);
        cmd.args(["-v", "error", "-show_streams", "-of", "json"])
            .arg(p);
        let mut json = String::new();
        let code = execute(&mut cmd, &Default::default(), 15, |err, line| {
            if !err {
                json.push_str(line);
            }
        })
        .unwrap();
        assert_eq!(code, 0);
        serde_json::from_str::<serde_json::Value>(&json).unwrap()
    };
    assert_eq!(probe(&preview.wav)["streams"][0]["duration"], "10.000000");
    let silent = dir.join("silent.mp4");
    fixture(
        &["-i", video.to_str().unwrap(), "-an", "-c:v", "copy"],
        &silent,
    );
    for (mode, video) in [(0, &video), (1, &video), (2, &video), (1, &silent)] {
        let (mut s, _) = Settings::parse(dir, "");
        s.mode = mode;
        s.keep_original = true;
        let (tx, rx) = mpsc::channel();
        let job = Job {
            tools: tools.clone(),
            s,
            stop: Arc::default(),
            tx,
        };
        let reply = thread::spawn(move || {
            while let Ok(event) = rx.recv_timeout(Duration::from_secs(5)) {
                if let Event::Mix(m, tx) = event {
                    if !m.original {
                        m.preview(m.levels, &Default::default()).unwrap();
                    }
                    tx.send(Some(m.levels)).unwrap();
                }
            }
        });
        let result = translate::merge(&job, video, &voice).unwrap().unwrap();
        let streams = probe(&result);
        let last = if mode == 0 { 2 } else { 1 };
        assert_eq!(streams["streams"][last]["tags"]["language"], "rus");
        assert_eq!(
            streams["streams"][last]["tags"]["handler_name"],
            "AI Translation"
        );
        assert!(video.is_file());
        assert!(
            translate::merge(&job, video, &voice).is_err(),
            "replacing a saved translation must fail"
        );
        fs::remove_file(result).unwrap();
        drop(job);
        reply.join().unwrap();
    }
}

#[test]
fn config_parity() {
    let ini = include_str!("../../../tests/fixtures/config_parity.ini");
    let mut warnings = vec![];
    let values = video_common::ini::parse(ini, &mut warnings);
    assert_eq!(values["output.template"], "title # part");
    assert_eq!(values["output.base_dir"], "folder\t# retained");
    assert_eq!(values["probe.double"], "");
    if std::env::var("VIDEO_EXPAND_LIMIT").is_ok() {
        assert!(warnings.iter().any(|w| w.contains("32")));
    }
    let (settings, warnings) = crate::config::Settings::parse(std::path::Path::new("."), ini);
    assert_eq!(settings.levels, [0.3, 1.25]);
    assert!(warnings.iter().any(|w| w.contains("original_volume")));
    assert_eq!(
        crate::config::Item::parse("https://www.youtube-nocookie.com/embed/clip", 0, || false)
            .unwrap()
            .platform,
        "YouTube"
    );
}
