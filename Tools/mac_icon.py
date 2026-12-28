"""Build the native Mac icon from the shared day icon, including in a source checkout."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

APP_ICONS = tuple("Assets.xcassets/AppIcon.appiconset/" + name for name in ("Daylight.png", "Night.png"))


def mac_icon(root):
    folder = root / ".build/Diary/Scenery"
    if folder.resolve() != folder:
        raise SystemExit("图标输出目录不可使用符号链接")
    folder.mkdir(parents=True, exist_ok=True)
    src = root / "Diary/Resources" / APP_ICONS[0]
    dst = folder / "Diary.icns"
    if not dst.is_symlink() and dst.is_file() and dst.stat().st_mtime >= src.stat().st_mtime:
        return
    with TemporaryDirectory(dir=folder) as temp:
        icons = Path(temp) / "Diary.iconset"
        icons.mkdir()
        for n in (16, 32, 128, 256, 512):
            for scale, suffix in ((1, ""), (2, "@2x")):
                target = icons / f"icon_{n}x{n}{suffix}.png"
                subprocess.run(["/usr/bin/sips", "-Z", str(n * scale), src, "--out", target],
                               stdout=subprocess.DEVNULL, check=True)
        part = icons.with_suffix(".icns")
        subprocess.run(["/usr/bin/iconutil", "-c", "icns", icons, "-o", part], check=True)
        part.replace(dst)


if __name__ == "__main__":
    mac_icon(Path(__file__).resolve().parents[1])
