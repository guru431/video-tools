use anyhow::{Context, Result, ensure};
use flate2::read::ZlibDecoder;
use sha2::{Digest, Sha256};
use std::{
    env,
    fs::{self, File},
    io::{self, Read},
    path::{Path, PathBuf},
    ptr::null_mut,
};
use windows_sys::Win32::{Storage::FileSystem::GetDiskFreeSpaceExW, System::LibraryLoader::*};

pub const NAMES: [&str; 5] = [
    "yt-dlp.exe",
    "deno.exe",
    "ffmpeg.exe",
    "ffprobe.exe",
    "vot-cli-live.exe",
];
pub const DLP: usize = 0;
pub const DENO: usize = 1;
pub const FFMPEG: usize = 2;
pub const PROBE: usize = 3;
pub const VOT: usize = 4;

#[derive(Clone)]
pub struct Tools {
    pub base: PathBuf,
    pub paths: [PathBuf; 5],
    pub warnings: Vec<String>,
}

fn resource(index: usize) -> Option<&'static [u8]> {
    // Windows keeps read-only resources mapped for the lifetime of the main module.
    unsafe {
        let module = GetModuleHandleW(std::ptr::null());
        let res = FindResourceW(module, (201 + index) as _, 10 as _);
        if res.is_null() {
            return None;
        }
        let size = SizeofResource(module, res);
        let data = LockResource(LoadResource(module, res));
        if data.is_null() || size == 0 {
            return None;
        }
        Some(std::slice::from_raw_parts(data.cast(), size as usize))
    }
}

fn verified(path: &Path, digest: &[u8]) -> bool {
    let Ok(mut file) = File::open(path) else {
        return false;
    };
    let mut sha = Sha256::new();
    io::copy(&mut file, &mut sha).is_ok() && sha.finalize()[..] == *digest
}

fn extract(dir: &Path, name: &str, blob: &[u8]) -> Result<PathBuf> {
    ensure!(blob.len() > 32, "Повреждён ресурс {name}");
    let (digest, zipped) = blob.split_at(32);
    let path = dir.join(name);
    if verified(&path, digest) {
        return Ok(path);
    }
    fs::create_dir_all(dir)?;
    let mut tmp = tempfile::NamedTempFile::new_in(dir)?;
    io::copy(
        &mut ZlibDecoder::new(zipped).take(512 * 1024 * 1024),
        tmp.as_file_mut(),
    )?;
    ensure!(
        verified(tmp.path(), digest),
        "Ошибка контрольной суммы {name}"
    );
    if let Err(e) = tmp.persist(&path)
        && !verified(&path, digest)
    {
        return Err(e.into());
    }
    Ok(path)
}

#[test]
fn cache_repairs_corruption_and_rejects_bad_payloads() {
    use std::io::Write;
    let dir = tempfile::tempdir().unwrap();
    let expected = b"bundled tool";
    let mut zip = flate2::write::ZlibEncoder::new(
        Sha256::digest(expected).to_vec(),
        flate2::Compression::fast(),
    );
    zip.write_all(expected).unwrap();
    let mut blob = zip.finish().unwrap();
    let path = extract(dir.path(), "tool", &blob).unwrap();
    fs::write(&path, "corrupt").unwrap();
    extract(dir.path(), "tool", &blob).unwrap();
    assert_eq!(fs::read(&path).unwrap(), expected);
    blob[0] ^= 1;
    assert!(extract(dir.path(), "tool", &blob).is_err());
    assert_eq!(fs::read(path).unwrap(), expected);
}

impl Tools {
    pub fn load(base: PathBuf) -> Self {
        let mut warnings = Vec::new();
        let data: [_; NAMES.len()] = std::array::from_fn(resource);
        let mut hash = Sha256::new();
        for blob in data.iter().flatten() {
            hash.update(&blob[..blob.len().min(32)])
        }
        let id = format!("{:x}", hash.finalize());
        let cache = env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)
            .map(|p| p.join("VideoDownloaderR").join("v22").join(&id[..16]));
        let paths = std::array::from_fn(|i| {
            let name = NAMES[i];
            let local = base.join(name);
            if local.is_file() {
                return local;
            }
            if let Some(blob) = data[i] {
                match cache
                    .as_ref()
                    .context("LOCALAPPDATA недоступен")
                    .and_then(|d| extract(d, name, blob))
                {
                    Ok(p) => return p,
                    Err(e) => warnings.push(format!("Не удалось распаковать {name}: {e:#}")),
                }
            }
            env::split_paths(&env::var_os("PATH").unwrap_or_default())
                .filter(|p| p.is_absolute())
                .map(|p| p.join(name))
                .find(|p| p.is_file())
                .unwrap_or(local)
        });
        Self {
            base,
            paths,
            warnings,
        }
    }

    pub fn preflight(&self, translate: bool, dual: bool) -> Result<()> {
        for (i, reason) in [
            (DLP, "загрузка невозможна"),
            (VOT, "нет AI-перевода"),
            (FFMPEG, "нет сведения дорожек"),
            (PROBE, "не работает режим «2 дорожки»"),
        ] {
            if i == DLP || (translate && (i != PROBE || dual)) {
                ensure!(
                    self.paths[i].is_file(),
                    "{} не найден — {reason}. Проверьте окружение.",
                    NAMES[i]
                );
            }
        }
        Ok(())
    }

    pub fn report(&self) -> String {
        let issues = [
            "загрузка невозможна",
            "YouTube требует JS-рантайм",
            "нет склейки и перевода",
            "нет режима «2 дорожки»",
            "нет AI-перевода",
        ];
        let mut lines = vec![format!("Каталог: {}\n", self.base.display())];
        for (i, file) in self.paths.iter().enumerate() {
            let status = if file.is_file() {
                format!("есть — {}", file.display())
            } else {
                format!("НЕТ — {}", issues[i])
            };
            lines.push(format!("{}: {status}", NAMES[i]));
        }
        lines.extend(self.warnings.clone());
        lines.join("\n")
    }
}

pub fn storage(folder: &Path) -> String {
    [("TEMP", env::temp_dir()), ("Назначение", folder.to_owned())]
        .map(|(name, path)| {
            let parent = path.ancestors().find(|p| p.is_dir()).unwrap_or(&path);
            let mut bytes = 0;
            let ok = unsafe {
                GetDiskFreeSpaceExW(
                    crate::wide(&parent.to_string_lossy()).as_ptr(),
                    &mut bytes,
                    null_mut(),
                    null_mut(),
                )
            };
            let mb = bytes / (1024 * 1024);
            let note = if ok == 0 {
                "свободное место неизвестно".into()
            } else {
                format!(
                    "свободно {mb} МиБ{}",
                    if mb < 256 {
                        " — мало места"
                    } else {
                        ""
                    }
                )
            };
            format!("{name}: {} — {note}", path.display())
        })
        .join("\n")
}
