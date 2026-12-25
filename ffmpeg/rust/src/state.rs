use crate::{
    config::{Config, Mode},
    media::string,
    run::Work,
    wide,
};
use anyhow::{Context, Result, bail, ensure};
use sha2::{Digest, Sha256};
use std::{
    collections::HashSet,
    env,
    fs::{self, File},
    io::Write,
    os::windows::io::AsRawHandle,
    path::{Path, PathBuf},
};
use tempfile::{Builder, NamedTempFile, TempDir};
use windows_sys::Win32::Storage::FileSystem::*;

pub fn key(p: &Path) -> String {
    string(p)
        .replace('\\', "/")
        .trim_end_matches('/')
        .to_lowercase()
}
pub fn size(p: &Path) -> u64 {
    p.metadata().map_or(0, |m| m.len())
}
pub fn append(p: &Path, suffix: &str) -> PathBuf {
    let mut buf = p.as_os_str().to_owned();
    buf.push(suffix);
    buf.into()
}
pub fn atomic(p: &Path, bytes: &[u8]) -> Result<()> {
    let parent = p.parent().unwrap();
    fs::create_dir_all(parent)?;
    let mut f = NamedTempFile::new_in(parent)?;
    f.write_all(bytes)?;
    f.persist(p)?;
    Ok(())
}
pub fn local() -> PathBuf {
    env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(env::temp_dir)
        .join("FFmpegConverter")
}
fn state_root(id: &str) -> PathBuf {
    let folder = env::var_os("FFCONV_STATE_DIR")
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| local().join("state"));
    folder.join(format!("{:x}", Sha256::digest(id.as_bytes())))
}
fn long_path(p: &Path) -> PathBuf {
    let mut buf = vec![0u16; 32768];
    for base in p.ancestors() {
        let n = unsafe {
            GetLongPathNameW(
                wide(&string(base)).as_ptr(),
                buf.as_mut_ptr(),
                buf.len() as u32,
            )
        } as usize;
        if n > 0 && n < buf.len() {
            return PathBuf::from(String::from_utf16_lossy(&buf[..n]))
                .join(p.strip_prefix(base).unwrap());
        }
    }
    p.into()
}
pub fn root(c: &Config) -> PathBuf {
    state_root(&key(&long_path(&c.dest())))
}
pub fn report(c: &Config) -> Result<String> {
    let path = root(c);
    let (mut ready, mut pending) = (0, 0);
    if path.is_dir() {
        walk(&path, None, &mut |p| {
            if key(&p).ends_with(".ffconv") {
                ready += 1
            } else if key(&p).ends_with(".ffconv.upload") {
                pending += 1
            }
            Ok(())
        })?;
    }
    Ok(format!(
        "Хранилище состояния: {}\nМанифесты: {ready}, незавершённые загрузки: {pending}",
        path.display()
    ))
}
fn walk(
    dir: &Path,
    exclude: Option<&str>,
    visit: &mut impl FnMut(PathBuf) -> Result<()>,
) -> Result<()> {
    for entry in fs::read_dir(dir).with_context(|| string(dir))? {
        let e = entry?;
        if e.file_name()
            .to_string_lossy()
            .starts_with(".ffconv-partial-")
        {
            continue;
        }
        let path = e.path();
        let ft = e.file_type()?;
        if ft.is_dir() {
            if exclude != Some(&key(&long_path(&path))) && !path.is_symlink() {
                walk(&path, exclude, visit)?
            }
        } else if path.is_file() {
            visit(path)?
        }
    }
    Ok(())
}

pub fn inputs(c: &Config, all: bool) -> Result<Vec<PathBuf>> {
    let src = c.src();
    ensure!(
        !c.get("folders.source").is_empty() && src.is_dir(),
        "Папка источника не найдена: {}",
        src.display()
    );
    let formats: HashSet<_> = c
        .get("other.format_files_in")
        .split(',')
        .map(|s| s.trim().trim_start_matches('.').to_ascii_lowercase())
        .collect();
    let mut files = vec![];
    let dest = key(&long_path(&c.dest()));
    let exclude = dest
        .starts_with(&(key(&long_path(&src)) + "/"))
        .then_some(dest);
    walk(&src, exclude.as_deref(), &mut |p| {
        if let Some(ext) = p.extension() {
            let ext = ext.to_string_lossy().to_ascii_lowercase();
            let recording =
                c.mode() == Mode::Asr && matches!(ext.as_str(), "wav" | "flac" | "opus");
            if (formats.contains(&ext) || recording && (all || !c.selected.is_empty()))
                && (all || c.selected.is_empty() || c.selected.contains(&p))
            {
                files.push(p)
            }
        }
        Ok(())
    })?;
    files.sort_by_cached_key(|f| string(f).replace('\\', "/"));
    Ok(files)
}

pub fn base(c: &Config, p: &Path) -> PathBuf {
    let file = c.dest().join(p.strip_prefix(c.src()).unwrap());
    if c.on("other.save_old_extension") {
        file
    } else {
        file.with_extension("")
    }
}

fn identity(p: &Path) -> Option<(u32, u32, u32)> {
    let f = File::open(p).ok()?;
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    let ok = unsafe { GetFileInformationByHandle(f.as_raw_handle(), &mut info) };
    (ok != 0).then_some((
        info.dwVolumeSerialNumber,
        info.nFileIndexHigh,
        info.nFileIndexLow,
    ))
}

#[derive(Default)]
pub struct Guard {
    names: HashSet<String>,
    ids: HashSet<(u32, u32, u32)>,
}
impl Guard {
    pub fn new(files: &[PathBuf]) -> Self {
        Self {
            names: files.iter().map(|p| key(p)).collect(),
            ids: files.iter().filter_map(|p| identity(p)).collect(),
        }
    }
    pub fn check(&self, p: &Path) -> Result<()> {
        ensure!(
            !p.is_dir() && !p.is_symlink(),
            "Цель занята: {}",
            p.display()
        );
        ensure!(
            !self.names.contains(&key(p))
                && (!p.exists() || identity(p).is_none_or(|id| !self.ids.contains(&id))),
            "Выход совпадает с исходником: {}",
            p.display()
        );
        Ok(())
    }
}

// All files are staged on the destination volume. Keep the backups until the
// last rename AND the atomic manifest write have both succeeded.
pub struct Stage {
    dir: Option<TempDir>,
    files: Vec<(PathBuf, PathBuf, bool)>,
}
impl Stage {
    pub fn new(parent: &Path, dry: bool) -> Result<Self> {
        let dir = if dry {
            None
        } else {
            fs::create_dir_all(parent)?;
            Some(
                Builder::new()
                    .prefix(".ffconv-partial-")
                    .tempdir_in(parent)?,
            )
        };
        Ok(Self { dir, files: vec![] })
    }
    pub fn dir(&self) -> &Path {
        self.dir.as_ref().unwrap().path()
    }
    pub fn add(&mut self, target: &Path, replace: bool) -> PathBuf {
        if self.dir.is_none() {
            return target.into();
        }
        let tmp = self.dir().join(target.file_name().unwrap());
        self.files.push((tmp.clone(), target.into(), replace));
        tmp
    }
    pub fn commit(mut self, w: &Work, finish: impl FnOnce() -> Result<()>) -> Result<()> {
        let Some(dir) = self.dir.take() else {
            return Ok(());
        };
        let mut published = vec![];
        let result = (|| -> Result<()> {
            for (i, (tmp, out, replace)) in self.files.iter().enumerate() {
                w.check()?;
                w.guard.check(out)?;
                ensure!(size(tmp) > 0, "Нет результата: {}", out.display());
                let backup = dir.path().join(format!(".backup-{i}"));
                if out.exists() {
                    ensure!(*replace, "Цель уже существует: {}", out.display());
                    let ok = unsafe {
                        ReplaceFileW(
                            wide(&string(out)).as_ptr(),
                            wide(&string(tmp)).as_ptr(),
                            wide(&string(&backup)).as_ptr(),
                            0,
                            std::ptr::null(),
                            std::ptr::null(),
                        )
                    };
                    if ok == 0 {
                        let err = std::io::Error::last_os_error();
                        if backup.exists() {
                            published.push((out, backup))
                        }
                        return Err(err.into());
                    }
                } else {
                    let ok = unsafe {
                        MoveFileW(wide(&string(tmp)).as_ptr(), wide(&string(out)).as_ptr())
                    };
                    if ok == 0 {
                        return Err(std::io::Error::last_os_error().into());
                    }
                }
                published.push((out, backup));
            }
            w.check()?;
            finish()
        })();
        if let Err(e) = result {
            let mut failed = false;
            for (out, backup) in published.into_iter().rev() {
                let undo = if backup.exists() {
                    fs::rename(backup, out)
                } else {
                    fs::remove_file(out)
                };
                if undo.is_err() {
                    failed = true
                }
            }
            if failed {
                bail!(
                    "{e:#}. Проверьте резервные копии в {}",
                    dir.keep().display()
                )
            }
            return Err(e);
        }
        Ok(())
    }
}

pub struct Manifest {
    pub file: PathBuf,
    pub upload: PathBuf,
    pub owned: Vec<PathBuf>,
    pub complete: bool,
    pub stale: bool,
    legacy: Option<PathBuf>,
}
impl Manifest {
    pub fn load(c: &Config, input: &Path, stem: &Path, sig: &str) -> Result<Self> {
        let rel = stem.strip_prefix(c.dest())?;
        let name = format!(".{}.ffconv", stem.file_name().unwrap().to_string_lossy());
        let local = stem.with_file_name(&name);
        let rel = rel.with_file_name(name);
        let file = root(c).join(&rel);
        let upload = append(&file, ".upload");
        let mut old = vec![local];
        for p in [c.dest(), long_path(&c.dest())] {
            let raw = string(&p).replace('\\', "/");
            for id in [key(&p), raw.trim_end_matches('/').to_ascii_lowercase()] {
                old.push(state_root(&id).join(&rel))
            }
        }
        let mut legacy = None;
        let mut contents = None;
        if !file.exists() {
            for p in old {
                if !c.dry() && c.remote() && !upload.exists() {
                    let u = append(&p, ".upload");
                    if let Ok(data) = fs::read_to_string(&u)
                        && data.lines().any(|l| l.starts_with("upload_id="))
                    {
                        atomic(&upload, data.as_bytes())?;
                        fs::remove_file(u)?;
                    }
                }
                if let Ok(data) = fs::read_to_string(&p)
                    && data.trim_start_matches('\u{feff}').lines().next()
                        == Some("# ffconv-manifest v1")
                {
                    legacy = Some(p);
                    contents = Some(data);
                    break;
                }
            }
        }
        let mut result = Self {
            file,
            upload,
            owned: vec![],
            complete: false,
            stale: false,
            legacy,
        };
        let prev = result.legacy.as_ref().unwrap_or(&result.file);
        let raw = match contents {
            Some(data) => data,
            None if !prev.exists() => return Ok(result),
            None => match fs::read_to_string(prev) {
                Ok(data) => data,
                Err(e) if e.kind() == std::io::ErrorKind::InvalidData => return Ok(result),
                Err(e) => return Err(e).context("Не удалось прочитать манифест"),
            },
        };
        let text = raw.trim_start_matches('\u{feff}');
        let field = |key: &str| text.lines().find_map(|s| s.strip_prefix(key));
        if field("state=") != Some("complete")
            || field("source=").is_none_or(|s| {
                let b = s.as_bytes();
                let path =
                    if b.len() >= 3 && b[0] == b'/' && b[1].is_ascii_alphabetic() && b[2] == b'/' {
                        PathBuf::from(format!("{}:{}", &s[1..2], &s[2..]))
                    } else {
                        PathBuf::from(s)
                    };
                key(&long_path(&path)) != key(&long_path(input))
            })
        {
            return Ok(result);
        }
        result.stale = field("settings=") != Some(sig)
            || field("source_size=").and_then(|s| s.parse::<u64>().ok()) != Some(size(input));
        let mut valid = !result.stale;
        for line in text.lines().filter_map(|s| s.strip_prefix("output=")) {
            let Some((bytes, path)) = line.split_once('|') else {
                valid = false;
                continue;
            };
            let path = PathBuf::from(path);
            if !path.is_file() || Some(size(&path)) != bytes.parse().ok() {
                valid = false
            }
            result.owned.push(path)
        }
        result.complete = valid && !result.owned.is_empty();
        if result.complete && !c.dry() && !c.overwrite() && result.legacy.is_some() {
            atomic(&result.file, raw.as_bytes())?;
            fs::remove_file(prev)?;
        }
        Ok(result)
    }
    pub fn save(&self, input: &Path, sig: &str, outputs: &[PathBuf]) -> Result<()> {
        let mut text = format!(
            "# ffconv-manifest v1\nsource={}\nsource_size={}\nsettings={sig}\n",
            input.display(),
            size(input)
        );
        for f in outputs {
            text += &format!("output={}|{}\n", size(f), f.display())
        }
        text += "state=complete\n";
        atomic(&self.file, text.as_bytes()).context("Запись манифеста")
    }
    pub fn clean(&self, w: &Work, stem: &Path, ext: &str, outputs: &[PathBuf]) -> Result<()> {
        let pattern = regex_lite::Regex::new(&format!(
            r"(?i)^{}( \(part\.[1-9][0-9]*\))?\.{}$",
            regex_lite::escape(&key(stem)),
            regex_lite::escape(ext)
        ))?;
        let keep: HashSet<_> = outputs.iter().map(|p| key(p)).collect();
        if w.c.overwrite() || self.stale {
            for old in &self.owned {
                if pattern.is_match(&key(old))
                    && !keep.contains(&key(old))
                    && old.is_file()
                    && w.guard.check(old).is_ok()
                {
                    if w.c.dry() {
                        w.log(&format!(
                            "После успешной обработки будет удалён прежний результат: {}",
                            old.display()
                        ));
                    } else {
                        w.log(&format!("Удаление прежнего результата: {}", old.display()));
                        if let Err(e) = fs::remove_file(old) {
                            w.log(&format!("Не удалось удалить {}: {e}", old.display()))
                        }
                    }
                }
            }
        }
        if !w.c.dry() {
            if let Some(p) = &self.legacy
                && let Err(e) = fs::remove_file(p)
            {
                w.log(&format!("Не удалось удалить {}: {e}", p.display()))
            }
            if w.c.remote() && self.upload.is_file() {
                fs::remove_file(&self.upload)?
            }
        }
        Ok(())
    }
}
