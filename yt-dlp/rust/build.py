"""Build the portable Windows release. Only the five named tools enter the PE."""
from pathlib import Path
from ctypes import WinDLL, WinError, c_void_p, c_wchar_p, c_int, c_uint, c_ushort
import argparse
import hashlib
import json
import os
import struct
import subprocess
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
APP = HERE.parent
NAME = "_VideoDownloaderR_v22.exe"
TOOLS = ("yt-dlp", "deno", "ffmpeg", "ffprobe", "vot-cli-live")
kernel = WinDLL("kernel32", use_last_error=True)
begin = kernel.BeginUpdateResourceW
begin.argtypes, begin.restype = [c_wchar_p, c_int], c_void_p
update = kernel.UpdateResourceW
update.argtypes = [c_void_p, c_void_p, c_void_p, c_ushort, c_void_p, c_uint]
end = kernel.EndUpdateResourceW
end.argtypes = [c_void_p, c_int]


def align(data):
    return data + bytes(-len(data) % 4)


def version_block(key, value=b"", children=()):
    text = isinstance(value, str)
    if text:
        value = (value + "\0").encode("utf-16le")
    length = len(value) // (2 if text else 1)
    body = align(struct.pack("<HHH", 0, length, text or not value) +
                 (key + "\0").encode("utf-16le")) + value
    for child in children:
        body = align(body) + child
    return struct.pack("<H", len(body)) + body[2:]


def file_version():
    fixed = struct.pack("<13I", 0xFEEF04BD, 0x10000, 22 << 16, 0, 22 << 16, 0,
                        0x3F, 0, 0x40004, 1, 0, 0, 0)
    info = {"ProductName": "Video Downloader (yt-dlp) v22",
            "FileDescription": "Video Downloader (Rust)", "OriginalFilename": NAME,
            "FileVersion": "22.0.0.0", "ProductVersion": "22.0.0.0"}
    table = version_block("040904B0", children=[version_block(k, v) for k, v in info.items()])
    trans = version_block("Translation", struct.pack("<HH", 0x409, 1200))
    return version_block("VS_VERSION_INFO", fixed, [version_block("StringFileInfo", children=[table]),
                                                   version_block("VarFileInfo", children=[trans])])


def resources(path, tools):
    handle = begin(str(path), False)
    if not handle:
        raise WinError()

    def put(kind, number, blob):
        if not update(handle, kind, number, 0, blob, len(blob)):
            raise WinError()

    manifest = {}
    try:
        icon = (APP / "downloader.ico").read_bytes()
        group = icon[:6]
        for i in range(struct.unpack_from("<H", icon, 4)[0]):
            header = icon[6 + i * 16:22 + i * 16]
            size, offset = struct.unpack_from("<II", header, 8)
            put(3, i + 1, icon[offset:offset + size])
            group += header[:12] + struct.pack("<H", i + 1)
        put(14, 1, group)
        put(16, 1, file_version())
        put(24, 1, b'''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
<assemblyIdentity name="VideoDownloaderR" version="22.0.0.0" type="win32" processorArchitecture="amd64"/>
<dependency><dependentAssembly>
<assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0"
 processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
</dependentAssembly></dependency>
<trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
<requestedExecutionLevel level="asInvoker" uiAccess="false"/>
</requestedPrivileges></security></trustInfo>
</assembly>''')
        for index, tool in enumerate(tools, 201):
            raw = tool.read_bytes()
            if raw[:2] != b"MZ":
                raise ValueError(f"{tool.name} is not a Windows binary")
            digest = hashlib.sha256(raw)
            print(f"Packing {tool.name} ({len(raw):,} bytes)", flush=True)
            put(10, index, digest.digest() + zlib.compress(raw, 6))
            manifest[tool.name] = digest.hexdigest()
    except BaseException:
        end(handle, True)
        raise
    if not end(handle, False):
        raise WinError()
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tools", type=Path, default=APP, help="directory with the five EXEs")
    parser.add_argument("--ffmpeg-dir", type=Path, help="optional directory with ffmpeg.exe and ffprobe.exe")
    parser.add_argument("--out", type=Path, default=APP)
    args = parser.parse_args()
    tools = [(args.ffmpeg_dir if args.ffmpeg_dir and name.startswith("ff") else args.tools)
             / (name + ".exe") for name in TOOLS]
    for tool in tools:
        if not tool.is_file():
            raise SystemExit(f"Missing dependency: {tool}")
    subprocess.run(["cargo", "build", "--release", "--locked"], cwd=HERE, check=True)
    target = HERE / os.environ.get("CARGO_TARGET_DIR", "target") / "release" / "video-downloader.exe"
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".build-rust-", dir=out) as stage:
        exe = Path(stage) / NAME
        exe.write_bytes(target.read_bytes())
        payload = resources(exe, tools)
        with exe.open("rb") as stream:
            sha = hashlib.file_digest(stream, "sha256").hexdigest()
        manifest = {"file": NAME, "sha256": sha, "version": "22.0.0.0", "tools": payload}
        (Path(stage) / (NAME + ".sha256")).write_text(f"{sha}  {NAME}\n", encoding="ascii", newline="\n")
        exe.with_suffix(".manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        exe.replace(out / NAME)
        for sidecar in Path(stage).iterdir():
            sidecar.replace(out / sidecar.name)
    print(out / NAME, sha)


if __name__ == "__main__":
    main()
