"""Manual Windows integration test of the v22 GUI with external tools."""
import ctypes
from contextlib import contextmanager
import functools
import hashlib
import json
import mmap
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

import win32api
import win32con as wc
import win32event
import win32gui as gui
import win32job
import win32process

APP = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(APP.parent / "tools"))
from rust_build import pe_checksum

NAME = "_VideoDownloaderR_v22.exe"
WINFORMS = "_VideoDownloader_v22.exe"
USER = ctypes.windll.user32


def wait(condition, message, seconds=30):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = condition()
        if result:
            return result
        time.sleep(0.05)
    raise RuntimeError(message)


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def check_resources(exe):
    module = win32api.LoadLibraryEx(str(exe), 0, 2)  # LOAD_LIBRARY_AS_DATAFILE
    try:
        # Icons, icon group, version and application manifest only.
        types = set(win32api.EnumResourceTypes(module))
        assert types == {3, 14, 16, 24}, types
    finally:
        win32api.FreeLibrary(module)


def run_tool(tool, *args):
    return subprocess.check_output([tool, *args], timeout=30,
                                   creationflags=subprocess.CREATE_NO_WINDOW)


class Fixture(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def media(root, ffmpeg):
    run_tool(ffmpeg, "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=160x96:r=10:d=6",
             "-f", "lavfi", "-i", "sine=frequency=300:duration=6",
             "-vcodec", "mpeg4", "-acodec", "aac", "-movflags", "+faststart", root / "clip.mp4")
    videos = []
    for i in (1, 2):
        shutil.copyfile(root / "clip.mp4", root / f"clip{i}.mp4")
        videos.append(f'<video controls><source src="/clip{i}.mp4" type="video/mp4">'
                      '<track kind="subtitles" srclang="ru" src="/sub.ru.vtt">'
                      '<track kind="subtitles" srclang="en" src="/sub.en.vtt"></video>')
    for lang in ("ru", "en"):
        (root / f"sub.{lang}.vtt").write_text(
            "WEBVTT\n\n00:00:00.500 --> 00:00:02.500\nhello\n\n", encoding="utf-8")
        (root / f"{lang}.html").write_text("<html><title>Clip</title>" + videos[0] + "</html>")
    (root / "embed.html").write_text("<html><title>Clip</title>" + videos[0] + "</html>")
    (root / "list.html").write_text("<html><title>Playlist</title>" + "".join(videos) + "</html>")


def control_text(hwnd, field):
    return window_text(gui.GetDlgItem(hwnd, field))


def window_text(hwnd):
    buf = ctypes.create_unicode_buffer(65536)
    USER.SendMessageW(hwnd, wc.WM_GETTEXT, len(buf), buf)
    return buf.value


def check_url_row(edit, paste, add):
    label = window_text(paste)
    assert label == "Вставить список"
    # WinForms paints its button itself. The URL edit uses the same form font.
    font = gui.SendMessage(paste, wc.WM_GETFONT) or gui.SendMessage(edit, wc.WM_GETFONT)
    dc = gui.GetDC(paste)
    try:
        old = gui.SelectObject(dc, font)
        width, _ = gui.GetTextExtentPoint32(dc, label)
        gui.SelectObject(dc, old)
    finally:
        gui.ReleaseDC(paste, dc)
    left, _, right, _ = gui.GetWindowRect(paste)
    assert right - left >= width + 16, (label, width, right - left)
    assert gui.GetWindowRect(edit)[2] < left and right < gui.GetWindowRect(add)[0]


def exercise(hwnd, url, dest, ffprobe, downloader):
    def child(field):
        return gui.GetDlgItem(hwnd, field)

    def text(field):
        return control_text(hwnd, field)

    def click(field):
        gui.SendMessage(child(field), wc.BM_CLICK, 0, 0)

    def set_text(field, s):
        USER.SendMessageW(child(field), wc.WM_SETTEXT, 0, s)

    def combo(field, index):
        gui.SendMessage(child(field), wc.CB_SETCURSEL, index, 0)
        gui.SendMessage(hwnd, wc.WM_COMMAND, field + (wc.CBN_SELCHANGE << 16), child(field))

    def submit(name, quality=3, subtitles=0):
        click(110)
        wait(lambda: gui.SendMessage(child(108), wc.LB_GETCOUNT) == 0, "clear queue")
        combo(113, quality)
        combo(117, subtitles)
        set_text(105, f"{url}/{name}")
        click(107)
        wait(lambda: gui.SendMessage(child(108), wc.LB_GETCOUNT) == 1, "add URL")
        if "list=" in name:
            wait(lambda: gui.IsWindowEnabled(child(118)), "playlist controls")
            set_text(118, "2")
            set_text(119, "2")
        download("Успешно: 1/1")

    def download(expected):
        click(143)
        wait(lambda: gui.IsWindowEnabled(child(144)), "start")
        wait(lambda: gui.IsWindowEnabled(child(143)), "finish")
        if expected not in text(141):
            raise AssertionError(text(140)[-1800:])
        print(text(141))

    assert text(101).startswith("yt-dlp: ") and "н/д" not in text(101)
    assert text(113) == "720p" and text(114) == "auto"
    check_url_row(child(105), child(106), child(107))
    submit("clip.mp4")
    assert (dest / "clip.mp4").stat().st_size
    assert str(downloader) in text(142)
    destinations = [line for line in text(140).splitlines() if line.startswith("[download] Destination:")]
    assert any(dest.name in line for line in destinations), destinations
    download("Пропущено (в архиве): 1")
    combo(115, 1)
    submit("clip.mp4", 0)
    assert (dest / "clip-audio-mp3.mp3").stat().st_size
    for q, lang in [(7, "ru"), (8, "en")]:
        submit(lang + ".html", q)
        assert any(dest.glob(f"*.{lang}.vtt"))
    submit("embed.html", subtitles=2)
    streams = json.loads(run_tool(ffprobe, "-v", "error", "-show_streams", "-of", "json",
                                  next(dest.glob("embed*.mp4"))))["streams"]
    assert any(stream["codec_type"] == "subtitle" for stream in streams)
    submit("list.html?list=test", subtitles=1)
    assert any(dest.glob("002-*.mp4")) and any(dest.glob("002-*.vtt"))
    assert not any(dest.glob("001-*.mp4"))
    click(120)
    click(122)
    set_text(121, "1")
    set_text(123, "4")
    click(124)
    submit("clip.mp4")
    cut = dest / "clip-1-4.mp4"
    info = json.loads(run_tool(ffprobe, "-v", "error", "-show_streams", "-of", "json", cut))
    assert abs(float(info["streams"][0]["duration"]) - 3) < 0.2


def exercise_winforms(hwnd, url, dest):
    # WinForms assigns native control IDs at runtime.
    controls = []
    gui.EnumChildWindows(hwnd, lambda h, _: controls.append(h), None)
    buttons = {window_text(h): h for h in controls if "button" in gui.GetClassName(h).lower()}
    paste = buttons["Вставить список"]
    add = next(h for name, h in buttons.items() if name.startswith("Добавить"))
    edit = min((h for h in controls if ".edit." in gui.GetClassName(h).lower()),
               key=lambda h: gui.GetWindowRect(h)[1])
    log = next(h for h in controls if "rich" in gui.GetClassName(h).lower())
    check_url_row(edit, paste, add)
    USER.SendMessageW(edit, wc.WM_SETTEXT, 0, url + "/clip1.mp4")
    gui.SendMessage(add, wc.BM_CLICK, 0, 0)
    gui.PostMessage(buttons["Начать загрузку"], wc.BM_CLICK, 0, 0)
    wait(lambda: "Успешно: 1/1" in window_text(log), "WinForms download")
    assert (dest / "clip1.mp4").stat().st_size
    assert any(dest.name in line for line in window_text(log).splitlines()
               if line.startswith("[download] Destination:")), window_text(log)[-1200:]


@contextmanager
def launch(exe, env, startup):
    flags = wc.CREATE_UNICODE_ENVIRONMENT
    if exe.name == NAME:
        flags |= wc.CREATE_SUSPENDED
    process, thread, pid, _ = win32process.CreateProcess(
        str(exe), f'"{exe}"', None, None, False, flags,
        env, str(exe.parent.parent), startup)

    def form():
        h = gui.FindWindow(None, "Video Downloader (yt-dlp) v22")
        if h and gui.IsWindowVisible(h) and win32process.GetWindowThreadProcessId(h)[1] == pid:
            return h
        return None

    try:
        if exe.name == NAME:
            # Start counting before the GUI runs. TotalProcesses includes children that already exited.
            job = win32job.CreateJobObject(None, f"DownloaderR-startup-{pid}")
            win32job.AssignProcessToJobObject(job, process)
            win32process.ResumeThread(thread)
        hwnd = wait(form, "no application window")
        if exe.name == NAME:
            wait(lambda: gui.IsWindowEnabled(gui.GetDlgItem(hwnd, 102)), "version check")
            counts = win32job.QueryInformationJobObject(job, win32job.JobObjectBasicAccountingInformation)
            assert counts["TotalProcesses"] == 1, f"Unexpected processes at startup: {counts}"
        yield hwnd
        gui.PostMessage(hwnd, wc.WM_CLOSE, 0, 0)
        assert win32event.WaitForSingleObject(process, 5000) == 0
        assert win32process.GetExitCodeProcess(process) == 0
    finally:
        if win32event.WaitForSingleObject(process, 0) != 0:
            win32api.TerminateProcess(process, 1)
            win32event.WaitForSingleObject(process, 5000)


def external_tool(name):
    local = APP / name
    if local.is_file():
        return local
    found = shutil.which(name)
    if not found:
        raise FileNotFoundError(f"Place {name} alongside {NAME} or on PATH")
    return Path(found)


def check(root):
    # The window is never shown on the user's desktop. The test only uses
    # the standard controls of the child process and a loopback HTTP server.
    desktop = f"DownloaderR-test-{os.getpid()}"
    USER.CreateDesktopW.restype = ctypes.c_void_p
    desk = USER.CreateDesktopW(desktop, None, None, 0, 0x1FF, None)
    if not desk or not USER.SetThreadDesktop(ctypes.c_void_p(desk)):
        raise ctypes.WinError()
    startup = win32process.STARTUPINFO()
    startup.lpDesktop = desktop
    base, cache, source, tools = (root / part for part in ("app", "cache", "site", "tools"))
    for directory in (base, cache, source, tools):
        directory.mkdir()
    dest = root / "тест [2]"
    ini = root / "settings.ini"
    ini.write_text(f"[output]\nbase_dir={dest}\ntemplate=%(id)s.%(ext)s\n"
                   "playlist_template=%(playlist_index)03d-%(id)s.%(ext)s\n", encoding="utf-8")
    env = dict(os.environ, LOCALAPPDATA=str(cache), TEMP=str(cache), TMP=str(cache),
               USERPROFILE=str(cache), APPDATA=str(cache), XDG_CONFIG_HOME=str(cache),
               YTDLP_CONFIG=str(ini), NO_PROXY="127.0.0.1", PATH=str(tools))
    for key in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
        env.pop(key, None)
    exe = base / NAME
    shutil.copyfile(APP / NAME, exe)
    with exe.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_COPY) as image:
        _, stored, computed = pe_checksum(image)
        assert stored == computed, f"{NAME}: PE checksum {stored:#x} != {computed:#x}"
    manifest = json.loads((APP / NAME).with_suffix(".manifest.json").read_text())
    assert checksum(exe) == manifest["sha256"]
    assert "tools" not in manifest
    check_resources(exe)
    with launch(exe, env, startup) as hwnd:
        assert control_text(hwnd, 101) == "yt-dlp: н/д"
    assert list(base.iterdir()) == [exe]
    assert not list(cache.rglob("*.exe"))

    downloader = tools / "yt-dlp.exe"
    shutil.copyfile(external_tool(downloader.name), downloader)
    with launch(exe, env, startup) as hwnd:
        version = control_text(hwnd, 101)
    assert version == "yt-dlp: " + run_tool(downloader, "--version").decode().strip(), version

    local = base / downloader.name
    local.write_bytes(b"no version resource")
    with launch(exe, env, startup) as hwnd:
        assert control_text(hwnd, 101) == "yt-dlp: н/д"
    shutil.copyfile(downloader, local)
    for name in ("ffmpeg.exe", "ffprobe.exe"):
        shutil.copyfile(external_tool(name), base / name)
    winforms = base / WINFORMS
    shutil.copyfile(APP / WINFORMS, winforms)
    hashes = {p: checksum(p) for p in base.glob("*.exe")}
    media(source, base / "ffmpeg.exe")
    handler = functools.partial(Fixture, directory=source)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}"
        try:
            with launch(winforms, env, startup) as hwnd:
                exercise_winforms(hwnd, url, dest)
            with launch(exe, env, startup) as hwnd:
                exercise(hwnd, url, dest, base / "ffprobe.exe", local)
        finally:
            server.shutdown()
    assert not (cache / "VideoDownloaderR").exists()
    assert {p: checksum(p) for p in base.glob("*.exe")} == hashes


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    if not __debug__:
        raise RuntimeError("Run without -O to enable assertions")
    with tempfile.TemporaryDirectory() as work:
        check(Path(work))
    print("External tools GUI OK")
