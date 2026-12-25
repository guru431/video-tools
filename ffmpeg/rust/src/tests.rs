use super::*;
use crate::{config::*, media::*, state::*};
use serde_json::json;
use std::fs;

fn config(ini: &str) -> Config {
    Config::from_ini(env::temp_dir(), ini)
}
#[test]
fn defaults_cover_the_template() {
    let c = config("");
    let mut section = "";
    for line in include_str!("../../config.ini.example")
        .lines()
        .map(str::trim)
    {
        if line.starts_with('[') {
            section = line.trim_matches(['[', ']']);
            continue;
        }
        if line.starts_with('#') {
            continue;
        }
        if let Some((k, default)) = line.split_once('=') {
            let key = format!("{section}.{}", k.trim());
            let expected = match key.as_str() {
                "video.quality" => "-23",
                "gpu.hw_accel" => "-intel",
                _ => default.trim(),
            };
            assert_eq!(c.get(&key), expected, "{key}");
        }
    }
    let c = config(
        "\u{feff}[Folders]\nsource=\"a #b\" # note\nSOURCE=unexpected\n[Video]\nrotation=+0\n[options]\ncopy_codecs=yes\ncreate_frame=yes\n[asr]\nenabled=yes",
    );
    assert_eq!(c.get("folders.source"), "a #b");
    assert_eq!(c.flag("video.rotation"), Some("0"));
    assert_eq!(c.mode(), Mode::Asr);
}
#[test]
fn nested_destination_and_unselected_inputs_stay_protected() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let mut c = Config::from_ini(
        dir.path().into(),
        "[folders]\nsource=in\ndestination=in/out\n[asr]\nenabled=yes",
    );
    let src = c.src();
    fs::create_dir_all(c.dest())?;
    fs::create_dir_all(src.join(".ffconv-partial-test"))?;
    for file in [
        "out/skip.mp4",
        ".ffconv-partial-test/x.mp4",
        "meeting.mp4",
        "voice.WAV",
    ] {
        fs::write(src.join(file), "test")?;
    }
    let all = inputs(&c, true)?;
    assert_eq!(all.len(), 2);
    assert_eq!(inputs(&c, false)?, [src.join("meeting.mp4")]);
    c.selected.push(src.join("voice.WAV"));
    assert_eq!(inputs(&c, false)?, c.selected);
    assert!(Guard::new(&all).check(&src.join("meeting.mp4")).is_err());
    Ok(())
}

#[test]
fn asr_restore_does_not_replace_an_existing_transcript() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let json = dir.path().join("[1] запись.asr.json");
    let txt = dir.path().join("[1] запись.txt");
    fs::write(&json, r#"{"segments":[]}"#)?;
    assert_eq!(asr::restore(&json)?, txt);
    fs::write(&txt, "исправлено вручную")?;
    assert!(asr::restore(&json).is_err());
    assert_eq!(fs::read_to_string(txt)?, "исправлено вручную");
    Ok(())
}

#[test]
fn corrupt_legacy_upload_does_not_hide_the_manifest() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let c = Config::from_ini(
        dir.path().into(),
        "[folders]\ndestination=out\n[remote]\nenabled=yes",
    );
    fs::create_dir_all(c.dest())?;
    let input = dir.path().join("clip.mov");
    let stem = c.dest().join("clip");
    fs::write(&input, "data")?;
    let legacy = c.dest().join(".clip.ffconv");
    fs::write(
        &legacy,
        format!(
            "# ffconv-manifest v1\nsource={}\nstate=complete\nsettings=old\n",
            input.display()
        ),
    )?;
    let upload = append(&legacy, ".upload");
    fs::write(&upload, [0xff])?;
    assert!(Manifest::load(&c, &input, &stem, "new")?.stale);
    assert_eq!(fs::read(upload)?, [0xff]);
    Ok(())
}

#[test]
fn missing_and_invalid_remote_settings_fail_before_an_upload() {
    let c = config("[audio]\ncodec=-aac\n[remote]\nwait_timeout=0060");
    let body = remote::job(
        &c,
        "u",
        Clip {
            start: 0,
            length: None,
        },
        "",
        false,
    )
    .unwrap();
    let value: serde_json::Value = serde_json::from_str(&body).unwrap();
    assert_eq!(value["params"]["audio"], json!({"codec":"copy"}));
    assert_eq!(value["wait_timeout"], 60);
    for ini in ["[video]\ncodec=-libx264", "[video]\nframerate=+29.97"] {
        let c = config(ini);
        assert!(
            remote::job(
                &c,
                "u",
                Clip {
                    start: 0,
                    length: None
                },
                "",
                false
            )
            .is_err()
        );
    }
    let c = config(
        "[video]\nquality=+22\nbitrate=+3500\nsubtitles=+meta\n[other]\nsubtitles_style=A \"quoted\" style",
    );
    let body = remote::job(
        &c,
        "u",
        Clip {
            start: 0,
            length: None,
        },
        "s",
        true,
    )
    .unwrap();
    let data: serde_json::Value = serde_json::from_str(&body).unwrap();
    let params = &data["params"];
    assert_eq!(params["subtitle_upload_id"], "s");
    assert_eq!(params["subtitle_style"], "A \"quoted\" style");
    assert_eq!(params["quality"], 22);
    assert!(params.get("bitrate").is_none());
    assert_eq!(data["dry_run"], true);
}

#[test]
fn planning_and_filters() {
    let auto = config("[video]\ncodec=-libx264\n[gpu]\nhw_accel=+nvidia");
    assert_eq!(gpu_encoder(&auto, &Default::default()).unwrap(), "");
    let c = config(
        "[video]\nquality=+22\nrotation=+2\n[split]\nlength=+00:00:10\nsplit_by_silence=yes\n[speed]\nplayback_speed=+5",
    );
    let clips = split(&c, 22., &[9, 19]).unwrap();
    assert_eq!(
        clips,
        vec![
            Clip {
                start: 0,
                length: Some(9)
            },
            Clip {
                start: 9,
                length: Some(10)
            },
            Clip {
                start: 19,
                length: None
            }
        ]
    );
    assert!(split(&c, 10001., &[]).is_err());
    let e = Encoding::new(&c, Path::new("x.mov"), "hevc_nvenc");
    assert!(e.video.contains(&"-cq".into()));
    assert_eq!(e.vf[0], "hwdownload");
    assert_eq!(e.af.join(","), "atempo=2.0,atempo=2.0,atempo=1.25");
    let c = config("[split]\nstart=+0-0-0\nlength=+0-0-3");
    assert_eq!(
        split(&c, 120., &[]).unwrap(),
        [Clip {
            start: 0,
            length: Some(3)
        }]
    );
    assert_eq!(
        Info::parse("  Audio: opus\n  Stream #0:2(eng): Audio: aac (LC), 48000\n").audio_ext(),
        "m4a"
    );
}
#[test]
fn rebase_subtitles() {
    let text =
        "WEBVTT\n\n00:01.000 --> 00:04.800 align:start\nОдин\n\n00:06.000 --> 00:09.000\nДва";
    let new = subtitle_window(
        text,
        true,
        Clip {
            start: 2,
            length: Some(3),
        },
        2.,
    )
    .unwrap();
    assert_eq!(
        new,
        "WEBVTT\n\n00:00:00.000 --> 00:00:01.400 align:start\nОдин\n"
    );
}
#[test]
fn manifest_failure_restores_all_parts() {
    let dir = tempfile::tempdir().unwrap();
    let p = dir.path().join("first");
    let q = dir.path().join("second");
    fs::write(&p, "original").unwrap();
    let (tx, _) = mpsc::channel();
    let work = Work::new(config(""), Arc::default(), tx);
    let mut stage = Stage::new(dir.path(), false).unwrap();
    fs::write(stage.add(&p, true), "new").unwrap();
    fs::write(stage.add(&q, true), "next").unwrap();
    let result = stage.commit(&work, || {
        assert_eq!(fs::read_to_string(&p)?, "new");
        bail!("manifest")
    });
    assert!(result.is_err());
    assert_eq!(fs::read_to_string(&p).unwrap(), "original");
    assert!(!q.exists());
    fs::hard_link(&p, &q).unwrap();
    assert!(Guard::new(&[p]).check(&q).is_err());
}
#[test]
fn remote_argument_order_and_units() {
    let c = config(
        "[video]\nbitrate=+3500\nrotation=+2\ncontainer=+m4v\n[audio]\nbitrate=+0128\n[options]\noverwrite_existing=yes",
    );
    assert_eq!(
        remote::job(
            &c,
            "u",
            Clip {
                start: 4,
                length: Some(7)
            },
            "",
            false
        )
        .unwrap(),
        r#"{"upload_id":"u","op":"cut","params":{"end":11,"start":4,"reencode":true,"codec":"h264","bitrate":3500000,"bitrate_cap_source":true,"resolution":"1280x720","keep_aspect":true,"fps":30,"rotate":2,"container":"mp4","threads":4,"audio":{"codec":"aac","bitrate":128,"channels":2,"rate":48000}},"prefer":"auto","wait_timeout":1800,"no_reuse":true}"#
    );
}
#[test]
fn common_transcript_fixtures() {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/fixtures/asr");
    let read = |name: &str| fs::read_to_string(fixtures.join(name)).unwrap();
    let json = |name: &str| {
        serde_json::from_str::<serde_json::Value>(&read(&format!("{name}.json"))).unwrap()
    };
    for (id, source) in [
        ("basic", "meeting.mp4"),
        ("escapes", "escapes.mkv"),
        ("chunks", "long.mp4"),
        ("empty", "silence.wav"),
        ("monologue", "lecture.mp3"),
    ] {
        let data = if id == "chunks" {
            json!({"chunks":[{"offset_seconds":0,"response":json("basic")},{"offset_seconds":1001,"response":json("escapes")}]})
        } else {
            json(id)
        };
        assert_eq!(
            asr::transcript(source, "2026-10-02 12:00", &data).unwrap(),
            read(&format!("{id}.txt"))
        );
    }
    assert_eq!(
        asr::window(&json!({"device":"CPU","job_timeout_sec":60,"max_seconds":2000})),
        Some(100)
    );
    assert_eq!(asr::plan(101, 100), vec![(0, 34), (34, 34), (68, 33)]);
    assert!(asr::window(&json!({"job_timeout_sec":0,"max_seconds":2000})).is_none());
}

#[test]
fn media_header_and_audio_extensions() {
    let info = Info::parse(include_str!("../../../tests/fixtures/ffmpeg-probe.txt"));
    assert_eq!(info.duration, 90123.45);
    assert_eq!(info.bitrate, Some(1808));
    assert_eq!(info.subs, 1);
    assert_eq!(info.tracks.len(), 7);
    for (row, ext) in info
        .tracks
        .iter()
        .zip(["opus", "m4a", "mp3", "flac", "ogg", "wav", "mka"])
    {
        assert_eq!(Info::parse(row).audio_ext(), ext);
    }
}

#[test]
fn doctor_checks_required_tools() {
    let mut c = config("[audio]\ncodec=+AAC\n[video]\ncodec=\n[other]\nformat_files_in=");
    assert_eq!(c.flag("audio.codec"), Some("aac"));
    assert_eq!(c.flag("video.codec"), config("").flag("video.codec"));
    assert!(c.validate().is_err());
    c.ff = std::path::PathBuf::new();
    assert!(!doctor(&c).1);
    c.set("remote.enabled", "yes");
    c.curl = std::env::current_exe().unwrap();
    assert!(doctor(&c).1);
    c.set("asr.enabled", "yes");
    assert!(!doctor(&c).1);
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
    let c = config(ini);
    assert_eq!(c.flag("video.codec"), Some("libx264"));
    assert_eq!(c.flag("audio.codec"), Some("opus"));
}

#[test]
fn remote_parity() -> Result<()> {
    let Some(dir) = std::env::var_os("VIDEO_JOB_FIXTURES") else {
        return Ok(());
    };
    let mut count = 0;
    for line in fs::read_to_string(Path::new(&dir).join("jobs"))?.lines() {
        let mut row = line.splitn(3, '|');
        let mut c = config("[video]\nquality=+23\n[remote]\nwait_timeout=0060");
        c.set("other.subtitles_style", "");
        let mut sub = "";
        match row.next().unwrap() {
            "quality" => (),
            "bitrate" => {
                c.set("video.quality", "-23");
                c.set("video.bitrate", "+3000");
            }
            "rotate_speed" => {
                c.set("video.rotation", "+2");
                c.set("speed.playback_speed", "+1.75");
            }
            k @ ("subs" | "subs_escapes") => {
                c.set("video.subtitles", "+burn");
                c.set(
                    "other.subtitles_style",
                    if k == "subs" {
                        "FontName=Arial,FontSize=24"
                    } else {
                        "Font\\Name=\"Шрифт\",Path=C:\\a/b\\c\t\r\n\x01\x1f"
                    },
                );
                sub = "sub";
            }
            "gpu" => {
                c.set("gpu.preset", "+p5");
                c.set("gpu.tune", "+hq");
                c.set("gpu.rc", "+vbr");
            }
            "audio_copy" => c.set("audio.codec", "-aac"),
            "container_map" => c.set("video.container", "+m4v"),
            k => panic!("unknown fixture {k}"),
        }
        let start = row.next().unwrap().parse()?;
        let clip = Clip {
            start,
            length: (start != 0).then_some(300),
        };
        assert_eq!(remote::job(&c, "u", clip, sub, false)?, row.next().unwrap());
        count += 1;
    }
    assert_eq!(count, 16);
    Ok(())
}

#[test]
fn transcript_parity() -> Result<()> {
    let Some(dir) = std::env::var_os("VIDEO_ASR_FIXTURES") else {
        return Ok(());
    };
    let data: serde_json::Value =
        serde_json::from_slice(&fs::read(Path::new(&dir).join("big.json"))?)?;
    let chunks = json!({"chunks":[{"offset_seconds":0,"response":data},{"offset_seconds":1500,"response":data}]});
    assert_eq!(
        asr::transcript("big.mp4", "2026-10-02 12:00", &chunks)?.as_bytes(),
        fs::read(Path::new(&dir).join("ps_big.txt"))?
    );
    Ok(())
}
