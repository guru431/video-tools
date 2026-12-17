"""Build the portable Windows GUI."""
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "tools"))
from rust_build import build

if __name__ == "__main__":
    build(HERE, "Downloader", "yt-dlp")
