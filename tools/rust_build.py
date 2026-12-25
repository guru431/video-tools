"""Build the Windows GUI with its icon, version and application manifest."""
from pathlib import Path
from ctypes import (WinDLL, WinError, POINTER, addressof, byref, c_char, c_int,
                    c_uint, c_ushort, c_void_p, c_wchar_p)
import argparse
import hashlib
import json
import mmap
import os
import re
import struct
import subprocess
import tempfile

config = Path(__file__).with_name("_build_common.ps1").read_text(encoding="utf-8-sig")
VERSION = re.search(r"\$script:BuildVersion\s*=\s*'(\d+\.\d+\.\d+\.\d+)'", config)[1]
MAJOR, MINOR, PATCH, BUILD = map(int, VERSION.split("."))

kernel = WinDLL("kernel32", use_last_error=True)
begin = kernel.BeginUpdateResourceW
begin.argtypes, begin.restype = [c_wchar_p, c_int], c_void_p
update = kernel.UpdateResourceW
update.argtypes = [c_void_p, c_void_p, c_void_p, c_ushort, c_void_p, c_uint]
end = kernel.EndUpdateResourceW
end.argtypes = [c_void_p, c_int]
checksum_mapped_file = WinDLL("imagehlp", use_last_error=True).CheckSumMappedFile
checksum_mapped_file.argtypes = [c_void_p, c_uint, POINTER(c_uint), POINTER(c_uint)]
checksum_mapped_file.restype = c_void_p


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


def file_version(name, product, tool):
    fixed = struct.pack("<13I", 0xFEEF04BD, 0x10000, *[(MAJOR << 16) | MINOR, (PATCH << 16) | BUILD] * 2,
                        0x3F, 0, 0x40004, 1, 0, 0, 0)
    info = {"ProductName": f"Video {product} ({tool}) v{MAJOR}",
            "FileDescription": f"Video {product} (Rust)", "OriginalFilename": name,
            "FileVersion": VERSION, "ProductVersion": VERSION}
    table = version_block("040904B0", children=[version_block(k, v) for k, v in info.items()])
    trans = version_block("Translation", struct.pack("<HH", 0x409, 1200))
    return version_block("VS_VERSION_INFO", fixed, [version_block("StringFileInfo", children=[table]),
                                                   version_block("VarFileInfo", children=[trans])])


def resources(path, product, tool, icon_file):
    handle = begin(str(path), False)
    if not handle:
        raise WinError()

    def put(kind, number, blob):
        if not update(handle, kind, number, 0, blob, len(blob)):
            raise WinError()

    try:
        icon = icon_file.read_bytes()
        group = icon[:6]
        for i in range(struct.unpack_from("<H", icon, 4)[0]):
            header = icon[6 + i * 16:22 + i * 16]
            size, offset = struct.unpack_from("<II", header, 8)
            put(3, i + 1, icon[offset:offset + size])
            group += header[:12] + struct.pack("<H", i + 1)
        put(14, 1, group)
        put(16, 1, file_version(path.name, product, tool))
        put(24, 1, b'''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
<assemblyIdentity name="VideoPRODUCTR" version="BUILD_VERSION" type="win32" processorArchitecture="amd64"/>
<dependency><dependentAssembly>
<assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0"
 processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
</dependentAssembly></dependency>
<trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
<requestedExecutionLevel level="asInvoker" uiAccess="false"/>
</requestedPrivileges></security></trustInfo>
</assembly>'''.replace(b"PRODUCT", product.encode("ascii")).replace(b"BUILD_VERSION", VERSION.encode("ascii")))
    except BaseException:
        end(handle, True)
        raise
    if not end(handle, False):
        raise WinError()


def pe_checksum(image):
    base = addressof(c_char.from_buffer(image))
    stored, computed = c_uint(), c_uint()
    header = checksum_mapped_file(base, len(image), byref(stored), byref(computed))
    if not header:
        raise WinError()
    # PE signature (4), COFF header (20), then 64 bytes to OptionalHeader.CheckSum.
    return header - base + 4 + 20 + 64, stored.value, computed.value


def build(here, product, tool):
    app = here.parent
    name = f"_Video{product}R_v{MAJOR}.exe"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=app)
    args = parser.parse_args()
    subprocess.run(["cargo", "build", "--release", "--locked"], cwd=here, check=True)
    target = here / os.environ.get("CARGO_TARGET_DIR", "target") / "release" / f"video-{product.lower()}.exe"
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".build-rust-", dir=out) as stage:
        exe = Path(stage) / name
        exe.write_bytes(target.read_bytes())
        resources(exe, product, tool, app / f"{product.lower()}.ico")
        with exe.open("r+b") as stream, mmap.mmap(stream.fileno(), 0) as image:
            offset, _, computed = pe_checksum(image)
            struct.pack_into("<I", image, offset, computed)
            image.flush()
        with exe.open("rb") as stream:
            sha = hashlib.file_digest(stream, "sha256").hexdigest()
        manifest = {"file": name, "sha256": sha, "version": VERSION}
        (Path(stage) / (name + ".sha256")).write_text(f"{sha}  {name}\n", encoding="ascii", newline="\n")
        exe.with_suffix(".manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        exe.replace(out / name)
        for sidecar in Path(stage).iterdir():
            sidecar.replace(out / sidecar.name)
    print(out / name, sha)
