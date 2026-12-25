"""Exercise the local release, real FFmpeg, Win32 and loopback service fixtures."""
from contextlib import contextmanager
import ctypes
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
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

import win32api
import win32con as wc
import win32event
import win32gui as gui
import win32process

APP = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(APP.parent / "tools"))
from rust_build import pe_checksum

NAME = "_VideoConverterR_v22.exe"
TITLE = "Video Converter (ffmpeg) v22"
WINFORMS = "_VideoConverter_v22.exe"
FIX = APP.parent / "tests" / "fixtures" / "asr"


def tool(name):
    for directory in (APP, APP.parent / "yt-dlp"):
        if (directory / name).is_file():
            return directory / name
    return Path(shutil.which(name) or name).resolve(strict=True)


def call(*args, env=None, rc=0):
    p = subprocess.run(args, env=env, capture_output=True, timeout=40,
                       creationflags=wc.CREATE_NO_WINDOW)
    text = (p.stdout + p.stderr).decode("utf-8", "replace")
    assert p.returncode == rc, (args, p.returncode, text)
    return text


def wait(condition, message):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        result = condition()
        if result:
            return result
        time.sleep(0.06)
    raise AssertionError(message)


def streams(path):
    data = call(tool("ffprobe.exe"), "-v", "error", "-show_streams", "-of", "json", path)
    return json.loads(data)["streams"]


def generate(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    call(tool("ffmpeg.exe"), "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=160x96:r=12",
         "-f", "lavfi", "-i", "sine=frequency=440", "-f", "lavfi", "-i", "sine=frequency=220",
         "-map", "0:v", "-map", "1:a", "-map", "2:a", "-metadata:s:a:1", "language=eng",
         "-t", "2.4", "-c:v", "libx264", "-threads", "1", "-c:a", "aac", path)


def local(root, run, video):
    target = root / "out" / video.parent.name
    stem = video.stem
    assert "ffmpeg" in run("", "--doctor")
    assert "DRY-RUN" in run("", "--dry-run")
    assert not target.parent.exists()
    subtitle = video.with_suffix(".en-US.srt")
    subtitle.write_text("1\n00:00:00,100 --> 00:00:02,200\nПривет\n\n", encoding="utf-8")
    run("[audio]\ntracks=all\n[video]\nsubtitles=+meta\ncontainer=+mkv\nresolution=+320x180")
    media = streams(target / (stem + ".mkv"))
    assert [s["codec_type"] for s in media] == ["video", "audio", "audio", "subtitle"]
    assert media[0]["width"] == 320 and media[-1]["tags"]["language"] == "eng"
    run("[video]\nsubtitles=+meta\ncontainer=+mkv\n[split]\nstart=+00-00-01\nlength=+00-00-01\n"
        "[speed]\nplayback_speed=+2.0\n")
    meta = target / (stem + " (part.1).mkv")
    cues = call(tool("ffmpeg.exe"), "-nostdin", "-v", "error", "-i", meta, "-map", "0:s:0", "-f", "srt", "-")
    assert "Привет" in cues and "00:00:00,5" in cues, cues
    run("[split]\nstart=+00-00-01\nlength=+00-00-01\n[video]\nsubtitles=+burn\n"
        "[speed]\nplayback_speed=+1.25\n[audio]\nnormalize=+dynaudnorm\ntracks=2")
    assert len(streams(target / (stem + " (part.1).mp4"))) == 2
    split = "[split]\nlength=+00-00-01\nsplit_by_silence=yes\n"
    run(split)
    assert len(list(target.glob("*(part.*).mp4"))) == 3
    assert "Пропущено: 1" in run(split)
    run("[video]\nquality=+22\n")
    assert not list(target.glob("*(part.*).mp4"))
    assert (target / (stem + ".mp4")).is_file()
    existing = (target / (stem + ".mp4")).read_bytes()
    assert "Пропущено: 1" in run("[video]\nquality=+30\n")
    assert (target / (stem + ".mp4")).read_bytes() == existing
    run("[options]\naudio_only=yes\n[audio]\ncodec=+libmp3lame\n")
    assert streams(target / (stem + ".mp3"))[0]["codec_name"] == "mp3"
    run("[options]\nextract_audio_copy=yes\n")
    assert streams(target / (stem + ".m4a"))[0]["codec_name"] == "aac"
    run("[options]\ncreate_frame=yes\nframe_interval=1\n")
    assert len(list((target / stem).glob("*.png"))) == 3
    unrelated = [target / stem / f"{stem}_{number}.png" for number in ("000001", "00042")]
    for path in unrelated:
        path.write_bytes(b"keep")
    run("[options]\ncreate_frame=yes\nframe_interval=2\n")
    assert all(path.read_bytes() == b"keep" for path in unrelated)
    assert not (target / stem / f"{stem}_00003.png").exists()
    assert len(list((target / stem).glob("*.png"))) == 4
    run("[options]\ncontact_sheet=4\n")
    assert streams(target / (stem + "_sheet.png"))[0]["width"] == 512
    run("[options]\ncopy_codecs=yes\noverwrite_existing=yes\n")
    assert len(streams(target / video.name)) == 3
    other = video.with_name("z.mp4")
    shutil.copyfile(video, other)
    run("[options]\nmerge_files=yes\n")
    assert float(streams(root / "out" / video.name)[0]["duration"]) > 4
    other.unlink()
    assert not list(root.rglob(".ffconv-partial-*"))
    other = video.with_suffix(".mkv")
    shutil.copyfile(video, other)
    assert "Совпадают имена" in run("[options]\noverwrite_existing=yes\n", rc=1)
    other.unlink()
    run("[options]\ncopy_codecs=yes\n[other]\nsave_old_extension=yes\nenable_log=yes\nlog_file=batch.log\n")
    assert (target / (video.name + ".mp4")).is_file() and (root / "batch.log").is_file()
    print("FFmpeg modes OK")


def text(h):
    buf = ctypes.create_unicode_buffer(8192)
    ctypes.windll.user32.SendMessageW(ctypes.c_void_p(h), wc.WM_GETTEXT, len(buf), buf)
    return buf.value


def click(h, control):
    gui.PostMessage(gui.GetDlgItem(h, control), wc.BM_CLICK, 0, 0)


def test_desktop():
    desktop = f"ConverterR-test-{os.getpid()}"
    user = ctypes.windll.user32
    user.CreateDesktopW.restype = ctypes.c_void_p
    desk = user.CreateDesktopW(desktop, None, None, 0, 0x1FF, None)
    if not desk or not user.SetThreadDesktop(ctypes.c_void_p(desk)):
        raise ctypes.WinError()
    startup = win32process.STARTUPINFO()
    startup.lpDesktop = desktop
    return startup


@contextmanager
def launch(exe, env, startup):
    process, _, pid, _ = win32process.CreateProcess(
        str(exe), f'"{exe}"', None, None, False, wc.CREATE_UNICODE_ENVIRONMENT,
        env, str(exe.parent.parent), startup)
    try:
        h = wait(lambda: gui.FindWindow(None, TITLE), "no converter window")
        assert win32process.GetWindowThreadProcessId(h)[1] == pid
        wait(lambda: gui.IsWindowVisible(h) and any(
            gui.GetWindowText(c).startswith("ffmpeg: ") and "определяется" not in gui.GetWindowText(c)
            for c in children(h)), "version")
        yield h
        gui.PostMessage(h, wc.WM_CLOSE, 0, 0)
        assert win32event.WaitForSingleObject(process, 5000) == 0
        assert win32process.GetExitCodeProcess(process) == 0
    finally:
        if win32event.WaitForSingleObject(process, 0) != 0:
            win32api.TerminateProcess(process, 1)
            win32event.WaitForSingleObject(process, 5000)


def children(h):
    result = []
    gui.EnumChildWindows(h, lambda child, _: result.append(child) or True, None)
    return result


def screenshot(h):
    """Render the client area on the private desktop without using the clipboard."""
    _, _, width, height = gui.GetClientRect(h)
    dc = gui.GetDC(h)
    mem = gui.CreateCompatibleDC(dc)
    bitmap = gui.CreateCompatibleBitmap(dc, width, height)
    old = gui.SelectObject(mem, bitmap)
    try:
        assert ctypes.windll.user32.PrintWindow(ctypes.c_void_p(h), ctypes.c_void_p(mem), 3)
        buf = ctypes.create_string_buffer(width * height * 4)
        n = ctypes.windll.gdi32.GetBitmapBits(ctypes.c_void_p(int(bitmap)), len(buf), buf)
        assert n == len(buf) and buf.raw.count(buf.raw[0]) < n * 0.9
        return width, height, buf.raw
    finally:
        gui.SelectObject(mem, old)
        gui.DeleteObject(bitmap)
        gui.DeleteDC(mem)
        gui.ReleaseDC(h, dc)


def reference_views(h, reference=None):
    def control(prefix):
        return next(c for c in children(h) if gui.GetWindowText(c).startswith(prefix))

    def press(c):
        point = win32api.MAKELONG(12, 9)
        gui.PostMessage(c, wc.WM_LBUTTONDOWN, 1, point)
        gui.PostMessage(c, wc.WM_LBUTTONUP, 0, point)

    def capture(name, hwnd):
        # A WinForms click may still be propagating enabled/disabled states
        # across the form. Never use a transitional frame as the reference.
        time.sleep(0.2)
        gui.RedrawWindow(hwnd, None, None, wc.RDW_INVALIDATE | wc.RDW_UPDATENOW | wc.RDW_ALLCHILDREN | wc.RDW_FRAME)
        frame = screenshot(hwnd)
        for _ in range(12):
            time.sleep(0.1)
            sample = screenshot(hwnd)
            if frame == sample:
                break
            frame = sample
        else:
            raise AssertionError(f"{name}: window has not settled")
        if reference is not None:
            width, height, pixels = reference[name]
            assert (width, height) == frame[:2], (name, width, height, frame[:2])
            # The edit caret can be in the opposite blink phase. Wait for
            # a matching frame without masking the text or any other region.
            for _ in range(12):
                if frame[2] == pixels:
                    break
                time.sleep(0.1)
                frame = screenshot(hwnd)
            if frame[2] != pixels:
                different = [i // 4 for i in range(0, len(pixels), 4)
                             if pixels[i:i+3] != frame[2][i:i+3]]
                if different:
                    xs = [i % width for i in different]
                    ys = [i // width for i in different]
                    raise AssertionError(f"{name}: {len(different)} different pixels, "
                                         f"x={min(xs)}..{max(xs)} y={min(ys)}..{max(ys)}")
        return frame

    assert gui.GetWindowText(h) == TITLE
    # Use the same non-edit control for the initial focus. PrintWindow can
    # include a stationary caret on a private desktop with no active user.
    thread = win32process.GetWindowThreadProcessId(h)[0]
    own = win32api.GetCurrentThreadId()
    user = ctypes.windll.user32
    assert user.AttachThreadInput(own, thread, True)
    try:
        gui.SetFocus(control("Состав пакета"))
    finally:
        user.AttachThreadInput(own, thread, False)
    views = {"main": capture("main", h)}
    panel = gui.GetParent(control("Состав пакета"))
    scrollable = bool(gui.GetWindowLong(panel, wc.GWL_STYLE) & wc.WS_VSCROLL)
    if reference is not None:
        assert scrollable == ("scrolled" in reference), "vertical scrollbar"
    if scrollable:
        gui.SendMessage(panel, wc.WM_VSCROLL, wc.SB_BOTTOM, 0)
        views["scrolled"] = capture("scrolled", h)
        assert views["scrolled"] != views["main"], "vertical scroll did not move the form"
        gui.SendMessage(panel, wc.WM_VSCROLL, wc.SB_TOP, 0)
    for label, name in [("Дополнительные настройки", "expanded"),
                        ("Сохранить только аудио", "audio"),
                        ("Без перекодирования", "copy"),
                        ("Расшифровать вместо конвертации", "asr")]:
        button = control(label)
        press(button)
        views[name] = capture(name, h)
        assert views[name] != views["main"], name
        press(button)
        time.sleep(0.25)
    for label, title in [("Наборы параметров", "Набор параметров кодирования"),
                         ("Состав пакета", "Состав пакета")]:
        press(control(label))
        popup = wait(lambda: gui.FindWindow(None, title), title)
        wait(lambda: gui.IsWindowVisible(popup), title)
        views[title] = capture(title, popup)
        gui.PostMessage(popup, wc.WM_CLOSE, 0, 0)
        wait(lambda: gui.IsWindowEnabled(h), title)
    return views


def compare_windows(root, exe, env, startup):
    legacy = root / WINFORMS
    shutil.copyfile(APP / WINFORMS, legacy)
    with launch(legacy, env, startup) as h:
        reference = reference_views(h)
    with launch(exe, env, startup) as h:
        reference_views(h, reference)
    print("WinForms and Rust client areas match")


def exercise(root, exe, env, video):
    config = exe.parent / "config.ini"
    config.write_text("[folders]\nsource=in\ndestination=gui\n[video]\nresolution=+160x96\n"
                      "[remote]\napi_key=hidden-test\n[asr]\napi_key=hidden-test\n", encoding="utf-8")
    before = config.read_bytes()
    startup = test_desktop()
    compare_windows(root, exe, env, startup)
    with launch(exe, env, startup) as main:
        h = gui.GetDlgItem(main, 100)
        ctrl = lambda i: gui.GetDlgItem(h, i)
        assert "не найден" not in text(gui.GetDlgItem(main, 101))
        for i in (156, 163):
            assert gui.GetWindowLong(ctrl(i), wc.GWL_STYLE) & wc.ES_PASSWORD
        # Use the actual Shell picker and verify that a DOS alias, if returned
        # by Windows, expands to the original long directory before display.
        original_source = text(ctrl(105))
        deep = root.joinpath(*(f"long-folder-selection-test-{i:02d}" for i in range(10)))
        deep.mkdir(parents=True)
        assert len(str(deep)) > 260
        click(h, 107)
        picker = wait(lambda: gui.FindWindow("#32770", "Select source folder"), "folder picker")
        wait(lambda: gui.IsWindowVisible(picker) and not gui.IsWindowEnabled(main), "folder picker startup")
        field = wait(lambda: next((c for c in children(picker)
                                   if gui.IsWindowVisible(c) and gui.GetClassName(c) == "Edit" and gui.GetDlgCtrlID(c) == 1152), None),
                     "folder name control")
        gui.SendMessage(field, wc.WM_SETTEXT, 0, str(deep))
        assert text(field) == str(deep)
        click(picker, 1)
        # IFileDialog re-enables its owner before GetResult updates the form.
        wait(lambda: gui.IsWindowEnabled(main) and text(ctrl(105)) != original_source,
             "folder selection not complete")
        selected = text(ctrl(105))
        assert len(selected) > 260 and os.path.samefile(selected, deep), selected
        gui.SendMessage(ctrl(105), wc.WM_SETTEXT, 0, original_source)
        click(h, 109)
        batch = wait(lambda: gui.FindWindow(None, "Состав пакета"), "no batch")
        wait(lambda: "Выбрано 1" in text(gui.GetDlgItem(batch, 11)), "no selection")
        tracks = gui.GetDlgItem(batch, 17)
        for _ in range(3):
            gui.PostMessage(batch, wc.WM_COMMAND, 17 | (wc.LBN_SELCHANGE << 16), tracks)
        wait(lambda: "№2" in text(gui.GetDlgItem(batch, 12)), "asynchronous track list")
        click(batch, 15)
        wait(lambda: gui.IsWindowEnabled(main), "batch still active")
        click(h, 111)
        profile = wait(lambda: gui.FindWindow(None, "Набор параметров кодирования"), "no profiles")
        gui.SendMessage(gui.GetDlgItem(profile, 10), wc.WM_SETTEXT, 0, "Тест")
        click(profile, 12)
        wait(lambda: gui.IsWindowEnabled(main), "profile still active")
        saved = (root / "cache" / "FFmpegConverter" / "profiles.json").read_text(encoding="utf-8")
        assert "hidden-test" not in saved and "Тест" in saved
        click(h, 134)
        click(h, 113)
        wait(lambda: gui.IsWindowEnabled(ctrl(115)), "GUI conversion result")
        assert text(ctrl(117)) == "Готово" and text(ctrl(119)) == "Файлов: 1 / 1"
        assert text(ctrl(121)) == "OK: 1   Ошибки: 0   Пропущено: 0" and "ffmpeg" in text(ctrl(122))
        assert (root / "gui" / video.parent.name / (video.stem + ".m4a")).exists()
        gui.PostMessage(main, wc.WM_COMMAND, 116, 0)
        log = wait(lambda: gui.FindWindow(None, "Журнал обработки"), "no log")
        assert "Записано" in text(gui.GetDlgItem(log, 10))
        click(log, 11)
        wait(lambda: gui.IsWindowEnabled(main), "log still active")
        # Stop must reach the server and leave the previous result untouched.
        with ThreadingHTTPServer(("127.0.0.1", 0), Service) as server:
            server.caps = 200
            server.jobs = []
            server.created = server.cancelled = 0
            server.interrupt = False
            server.state = "waiting_gpu"
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                click(h, 134)
                wait(lambda: gui.IsWindowEnabled(ctrl(210)), "video controls")
                click(h, 152)
                gui.SendMessage(ctrl(155), wc.WM_SETTEXT, 0, f"http://127.0.0.1:{server.server_port}/v1")
                gui.SendMessage(ctrl(156), wc.WM_SETTEXT, 0, "test-only")
                click(h, 113)
                wait(lambda: "Ожидание карты" in text(ctrl(117)), "remote job")
                click(h, 114)
                wait(lambda: gui.IsWindowEnabled(ctrl(113)), "cancel")
                assert text(ctrl(117)) == "Отменено" and server.cancelled == 1
                assert gui.SendMessage(ctrl(118), wc.WM_USER + 8, 0, 0) < 100  # PBM_GETPOS
                assert not list((root / "gui").rglob(".ffconv-partial-*"))
                assert not (root / "gui" / video.parent.name / video.name).exists()
            finally:
                server.shutdown()
    assert config.read_bytes() == before
    print("GUI OK")


class Service(BaseHTTPRequestHandler):
    """One loopback server implementing the two v22 protocols."""

    def log_message(self, *_):
        pass

    def reply(self, body, code=200):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def request_body(self):
        assert self.headers["Authorization"] == "Bearer test-only"
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def do_GET(self):
        self.request_body()
        server = self.server
        if self.path == "/speech/limits":
            self.reply(dict(max_seconds=server.limit, job_timeout_sec=60, max_bytes=0,
                            device="cpu", languages=["ru"], diarization=True))
        elif self.path == "/v1/capabilities":
            self.reply(dict(args_version=2, limits=dict(chunk_size=13001),
                            encoders=dict(cpu=["libx264"]), ops={}), server.caps)
        elif self.path == "/v1/uploads/u":
            self.reply(dict(received=len(server.upload)))
        elif self.path == "/v1/uploads/u/probe":
            self.reply(dict(duration=2.4), 404 if getattr(server, "conflict", False) else 200)
        elif self.path == "/v1/jobs/job":
            self.reply(dict(state=server.state, progress=50))
        elif self.path == "/v1/jobs/job/outputs":
            self.reply(dict(count=1, outputs=[dict(bytes=len(server.upload))]))
        elif self.path == "/v1/jobs/job/result":
            self.reply(server.upload if server.valid else b"short")
        else:
            self.reply({}, 404)

    def do_PATCH(self):
        data = self.request_body()
        start = len(self.server.upload)
        assert self.path == "/v1/uploads/u"
        assert self.headers["Content-Range"].startswith(f"bytes {start}-{start+len(data)-1}/")
        if self.server.interrupt and start > 0:
            self.reply({}, 400)
            return
        if getattr(self.server, "partial", False):
            self.server.partial = False
            self.server.upload += data[:len(data)//2]
            self.reply(b"\xff", 503)
            return
        self.server.upload += data
        if getattr(self.server, "lost_ack", False):
            self.server.lost_ack = False
            self.reply({}, 409)
            return
        self.reply(dict(received=len(self.server.upload)))

    def do_POST(self):
        data = self.request_body()
        server = self.server
        if self.path == "/speech/transcriptions":
            assert b"fLaC" in data and b"whisperx" in data
            server.asr += 1
            if server.asr == 1:
                self.reply(b"\xff", 503)
            else:
                self.reply((FIX / "basic.json").read_bytes(), server.asr_code)
        elif self.path == "/v1/uploads":
            server.created += 1
            server.upload = b""
            self.reply(dict(upload_id="u"))
        elif self.path == "/v1/uploads/u/complete":
            assert json.loads(data) == dict(size=len(server.upload), sha256=hashlib.sha256(server.upload).hexdigest())
            self.reply(dict(status="complete"), 409 if getattr(server, "conflict", False) else 200)
        elif self.path == "/v1/jobs":
            job = json.loads(data)
            assert job["upload_id"] == "u" and job["params"]["codec"] == "h264"
            server.jobs.append(job)
            self.reply(dict(job_id=getattr(server, "jid", "job")))
        else:
            self.reply({}, 404)

    def do_DELETE(self):
        self.request_body()
        self.server.cancelled += 1
        self.reply({})


def services(root, run, video):
    with ThreadingHTTPServer(("127.0.0.1", 0), Service) as server:
        server.daemon_threads = True
        server.caps = server.asr_code = 200
        server.limit = 3600
        server.asr = server.created = server.cancelled = 0
        server.interrupt = True
        server.valid = False
        server.state = "done"
        server.jobs = []
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}"
        try:
            out = root / "out" / video.parent.name
            remote = ("[options]\noverwrite_existing=yes\n[remote]\nenabled=yes\n"
                      f"endpoint={url}/v1/\napi_key=test-only\n")
            run(remote, "--dry-run")
            command = remote.replace("api_key=test-only", "api_key_command=if ('я' -eq [char]1103) { Write-Output 'test-only' }")
            assert "test-only" not in run(command, "--dry-run")
            assert not server.created
            previous = (out / video.name).read_bytes()
            run(remote, rc=1)
            assert len(server.upload) == 13001
            server.interrupt = False
            server.partial = server.lost_ack = True
            run(remote, rc=1)
            assert not server.partial and not server.lost_ack
            assert server.upload == video.read_bytes() and server.created == 1
            assert (out / video.name).read_bytes() == previous
            assert len(server.jobs) == 1
            server.valid = True
            assert "Возобновление" in run(remote)
            assert len(server.jobs) == 1 and not list(root.rglob("*.ffconv.upload"))
            assert (out / video.name).read_bytes() == video.read_bytes()
            server.conflict = True
            run(remote, rc=1)
            assert not list(root.rglob("*.ffconv.upload"))
            server.conflict = False
            for server.jid in (".", "../uploads/x"):
                assert "job_id" in run(remote, rc=1)
            server.jid = "job"
            server.caps = 403
            assert "Локальная обработка не началась" in run(remote + "on_failure=local\n", rc=1)
            server.caps = 200
            server.state = "failed"
            assert "Посчитано локально: 1" in run(remote + "on_failure=local\n", rc=1)
            server.state = "done"
            run(remote, "--remote-selftest")
            assert server.jobs[-2]["dry_run"] and "dry_run" not in server.jobs[-1]
            binary = root / "ffmpeg.exe"
            binary.rename(root / "ffmpeg.off")
            try:
                result = run(remote + "[split]\nlength=+00-00-01\n")
                assert "Без локального FFmpeg" in result
                assert [v["params"]["start"] for v in server.jobs[-3:]] == [0, 1, 2]
            finally:
                (root / "ffmpeg.off").rename(binary)
            asr = ("[split]\nlength=+bad\n[remote]\nenabled=yes\n[asr]\nenabled=yes\n"
                   f"endpoint={url}/missing {url}\napi_key=test-only\naudio_track=2\n")
            assert "test-only" not in run(asr, "--dry-run")
            assert server.asr == 0
            run(asr)
            assert server.asr == 2
            txt = out / (video.stem + ".txt")
            raw = out / (video.stem + ".asr.json")
            assert raw.read_bytes() == (FIX / "basic.json").read_bytes()
            expected = (FIX / "basic.txt").read_bytes().replace(b"meeting.mp4", video.name.encode())
            assert txt.read_bytes() == expected
            assert "Пропущено: 1" in run(asr)
            run("", "--asr-restore", raw, rc=1)
            txt.unlink()
            run("", "--asr-restore", raw)
            assert txt.read_bytes() == expected.replace(video.name.encode(), video.stem.encode())
            server.limit = 2
            run(asr + "[options]\noverwrite_existing=yes\n")
            assert [v["offset_seconds"] for v in json.loads(raw.read_text(encoding="utf-8"))["chunks"]] == [0, 1, 2]
            server.asr_code = 504
            n = server.asr
            run(asr + "[options]\noverwrite_existing=yes\n", rc=1)
            assert server.asr == n + 1
            print("Remote and ASR OK")
        finally:
            server.shutdown()


def check(root):
    exe = root / NAME
    shutil.copyfile(APP / NAME, exe)
    with exe.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_COPY) as image:
        _, stored, computed = pe_checksum(image)
        assert stored == computed, f"{NAME}: PE checksum {stored:#x} != {computed:#x}"
    manifest = json.loads((APP / NAME).with_suffix(".manifest.json").read_text())
    assert manifest["file"] == NAME and manifest["sha256"] == hashlib.sha256(exe.read_bytes()).hexdigest()
    assert win32api.GetFileVersionInfo(str(exe), "\\")["FileVersionMS"] == 22 << 16
    cache = root / "cache"
    cache.mkdir()
    env = dict(os.environ, LOCALAPPDATA=str(cache), TEMP=str(cache), TMP=str(cache),
               FFCONV_STATE_DIR=str(cache / "state"), FFCONV_ASR_NOW="2026-10-02 12:00",
               REMOTE_POLL_SECONDS="1", REMOTE_RETRY_SECONDS="0", REMOTE_HTTP_RETRIES="2",
               ASR_RETRY_WAIT="0", ASR_RETRIES="1", NO_PROXY="127.0.0.1",
               PATH=str(cache), CURL_BIN=str(Path(os.environ["SystemRoot"]) / "System32" / "curl.exe"))
    for name in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
        env.pop(name, None)
    shutil.copyfile(tool("ffmpeg.exe"), root / "ffmpeg.exe")
    video = root / "in" / "Записи [1]" / "It's 50%!.mp4"
    generate(video)
    original = video.read_bytes()

    def run(settings, *args, rc=0):
        ini = root / "config.ini"
        ini.write_text("[folders]\nsource=in\ndestination=out\n" + settings, encoding="utf-8")
        before = ini.read_bytes()
        result = call(exe, *(args or ["--run"]), env=env, rc=rc)
        assert before == ini.read_bytes() and video.read_bytes() == original
        return result

    local(root, run, video)
    services(root, run, video)
    exercise(root, exe, env, video)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    if not __debug__:
        raise RuntimeError("Run without -O to enable assertions")
    with tempfile.TemporaryDirectory() as work:
        check(Path(work))
