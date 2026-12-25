use crate::{config::Proxy, wide};
use anyhow::{Context, Result, ensure};
use std::{
    ffi::c_void,
    ptr::{null, null_mut},
};
use windows_sys::Win32::Networking::WinHttp::*;

struct Internet(*mut c_void);
impl Internet {
    fn new(raw: *mut c_void) -> Result<Self> {
        if raw.is_null() {
            return Err(std::io::Error::last_os_error().into());
        }
        Ok(Self(raw))
    }
}
impl Drop for Internet {
    fn drop(&mut self) {
        unsafe {
            WinHttpCloseHandle(self.0);
        }
    }
}

fn check(code: i32) -> Result<()> {
    if code == 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(())
}

pub fn latest(proxy: &Proxy) -> Result<(String, String)> {
    ensure!(
        !proxy.enabled() || proxy.kind == "http",
        "Проверка обновлений поддерживает только HTTP-прокси"
    );
    let mut body = Vec::new();
    unsafe {
        let address = wide(&proxy.address());
        let (mode, server) = if proxy.enabled() {
            (WINHTTP_ACCESS_TYPE_NAMED_PROXY, address.as_ptr())
        } else {
            (WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null())
        };
        let session = Internet::new(WinHttpOpen(
            wide("yt-dlp-gui/1.0").as_ptr(),
            mode,
            server,
            null(),
            0,
        ))?;
        check(WinHttpSetTimeouts(session.0, 15000, 15000, 15000, 15000))?;
        let conn = Internet::new(WinHttpConnect(
            session.0,
            wide("api.github.com").as_ptr(),
            443,
            0,
        ))?;
        let req = Internet::new(WinHttpOpenRequest(
            conn.0,
            null(),
            wide("/repos/yt-dlp/yt-dlp/releases/latest").as_ptr(),
            null(),
            null(),
            null(),
            WINHTTP_FLAG_SECURE,
        ))?;
        if proxy.enabled() && proxy.auth() {
            check(WinHttpSetCredentials(
                req.0,
                WINHTTP_AUTH_TARGET_PROXY,
                WINHTTP_AUTH_SCHEME_BASIC,
                wide(&proxy.user).as_ptr(),
                wide(&proxy.pass).as_ptr(),
                null_mut(),
            ))?;
        }
        check(WinHttpSendRequest(req.0, null(), 0, null(), 0, 0, 0))?;
        check(WinHttpReceiveResponse(req.0, null_mut()))?;
        let mut status = 0u32;
        let mut size = 4;
        check(WinHttpQueryHeaders(
            req.0,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            null(),
            (&mut status as *mut u32).cast(),
            &mut size,
            null_mut(),
        ))?;
        ensure!(
            !matches!(status, 403 | 429),
            "Лимит GitHub API (HTTP {status})"
        );
        ensure!(status == 200, "GitHub HTTP {status}");
        let mut buf = [0u8; 16384];
        loop {
            let mut count = 0;
            check(WinHttpReadData(
                req.0,
                buf.as_mut_ptr().cast(),
                buf.len() as u32,
                &mut count,
            ))?;
            if count == 0 {
                break;
            }
            body.extend_from_slice(&buf[..count as usize]);
            ensure!(body.len() < 4 * 1024 * 1024, "Ответ GitHub слишком большой");
        }
    }
    parse(&body)
}

fn parse(body: &[u8]) -> Result<(String, String)> {
    let data: serde_json::Value = serde_json::from_slice(body)?;
    let tag = data["tag_name"].as_str().context("Нет версии yt-dlp")?;
    let link = data["assets"]
        .as_array()
        .and_then(|a| a.iter().find(|x| x["name"] == "yt-dlp.exe"))
        .and_then(|x| x["browser_download_url"].as_str())
        .filter(|url| url.starts_with("https://github.com/yt-dlp/yt-dlp/releases/"))
        .unwrap_or("https://github.com/yt-dlp/yt-dlp/releases/latest");
    Ok((tag.into(), link.into()))
}

#[test]
fn release_selects_only_the_windows_download() {
    let (_,url)=parse(br#"{"tag_name":"new","assets":[{"name":"yt-dlp.exe","browser_download_url":"file:wrong"}]}"#).unwrap();
    assert!(url.ends_with("/releases/latest"));
    let (_,url)=parse(br#"{"tag_name":"new","assets":[{"name":"yt-dlp.exe","browser_download_url":"https://github.com/yt-dlp/yt-dlp/releases/download/new/yt-dlp.exe"}]}"#).unwrap();
    assert!(url.ends_with("/new/yt-dlp.exe"));
}
