"""Prepare Lite MSL for runtime compilation with Command Line Tools."""
from pathlib import Path
import hashlib
import subprocess
import sys

root = Path(sys.argv[1]).resolve()
tools = root / "tools"
tier = sys.argv[2] if len(sys.argv) > 2 else "1080"
if tier not in ("1080", "2160"):
    sys.exit("Expected Lite tier 1080 or 2160")


def source_variant(relative, digest):
    path = tools / relative
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(f"Expected the v3.2 FSR source generator at {path}")
    # Retain the port's MSL generation, reflection and binding manifest. The
    # adapter passes each source to Metal at pipeline creation instead.
    lines = data.decode().splitlines(keepends=True)
    source = "".join(line for line in lines if not (
        ('run(["xcrun"' in line and '--version' not in line)
        or '"-c", metal, "-o", air]' in line))
    source = source.replace("metallib", "metal")
    for version in ('run(["xcrun","metal","--version"])', 'run(["xcrun", "metal", "--version"])'):
        source = source.replace(version, 'b"runtime-metal-2.3"')
    source = source.replace("tools/compile_fsr411.py", "tools/winmac_compile_fsr411.py")
    dest = path.with_name("winmac_" + path.name)
    dest.write_text(source)
    return dest


source_variant("compile_fsr411.py", "43831cfb48487f0d4b5198d80b100a4a7d02ac42a62fdccc5d834643340a07c3")
lite = source_variant("fsr412/compile_fsr412.py", "6f303589575cb9569760d5bc2e22fc02d232e4be38882d1bb95277845f164f20")
for exposure in ("0", "1"):
    subprocess.run([sys.executable, "-I", "-B", lite, "--root", root, "--builddir", root / "build",
                    "--res", tier, "--depth-inverted", "1", "--low-res-mv", "1", "--jittered-mv", "0",
                    "--colorspace", "0", "--auto-exposure", exposure, "--optimize", "1", "--ultra-performance", "0",
                    "--external-post-cnb", "1", "--lossy", "0", "--pixelization-fix", "0"], check=True)
subprocess.run([sys.executable, "-I", "-B", tools / "fsr412/native_model.py", "--tier", tier,
                "--preset", "normal", "--outdir", root / f"build/fsr412_native_{tier}",
                "--profile", "int8-lite", "--root", root], check=True)
