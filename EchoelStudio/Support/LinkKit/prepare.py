"""Stage the pinned, prebuilt iOS SDK locally. Never publish the vendor files."""
import hashlib
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
URL = "https://github.com/Ableton/LinkKit/releases/download/LinkKit-4.1/LinkKit.zip"
SIZE = 108268221
DIGEST = "25b101597d2c138310237bc21f8483b70aec2b93e4d101f26487d9efe437e613"


def verify(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if path.stat().st_size != SIZE or digest.hexdigest() != DIGEST:
        raise ValueError("Unexpected SDK length or SHA-256. Refusing to stage LinkKit.")


def stage(path, output):
    verify(path)
    sdk = output / "LinkKit"
    with zipfile.ZipFile(path) as archive:
        suffix = "LinkKit.xcframework/Info.plist"
        roots = [name[:-len(suffix)] for name in archive.namelist()
                 if name.endswith(suffix) and "__MACOSX" not in name]
        if len(roots) != 1:
            raise ValueError(f"Expected a single LinkKit SDK directory, found {roots}")
        prefix, = roots
        print("SDK root:", repr(prefix))
        for item in archive.infolist():
            if item.is_dir() or not item.filename.startswith(prefix):
                continue
            name = item.filename[len(prefix):]
            if name != "LICENSE.md" and not name.startswith(("LinkKit.xcframework/", "LinkKitResources.bundle/")):
                continue
            if ".." in Path(name).parts:
                raise ValueError("Invalid archive path")
            target = sdk / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item) as source, target.open("xb") as dest:
                shutil.copyfileobj(source, dest)
    framework = sdk / "LinkKit.xcframework"
    if not any((sdk / "LinkKitResources.bundle").rglob("*.strings")):
        raise ValueError("LinkKit localizations missing")
    libraries = plistlib.loads((framework / "Info.plist").read_bytes())["AvailableLibraries"]
    required = ("ABLLink.h", "ABLLinkSettingsViewController.h")
    for variant in ("", "simulator"):
        matches = [lib for lib in libraries if lib["SupportedPlatform"] == "ios"
                   and lib.get("SupportedPlatformVariant", "") == variant
                   and "arm64" in lib["SupportedArchitectures"]]
        if len(matches) != 1:
            raise ValueError(f"Expected one arm64 iOS slice for {variant or 'device'}")
        lib = matches[0]
        root = framework / lib["LibraryIdentifier"]
        if not (root / lib["LibraryPath"]).is_file() or not lib["LibraryPath"].endswith(".a"):
            raise ValueError("Expected static library")
        headers = root / lib["HeadersPath"]
        if not variant:
            shutil.copytree(headers, sdk / "Headers")
        for name in required:
            if (headers / name).read_bytes() != (sdk / "Headers" / name).read_bytes():
                raise ValueError(f"Mismatched headers for {name}")
    return sdk


def main():
    with tempfile.TemporaryDirectory(prefix=".linkkit-", dir=HERE) as tmp:
        tmp = Path(tmp)
        archive = tmp / "LinkKit.zip"
        subprocess.run(["curl", "--fail", "--location", "--proto", "=https",
                        "--proto-redir", "=https", "--retry", "2", "--max-time", "180",
                        "--silent", "--show-error", "--output", str(archive), URL], check=True)
        sdk = stage(archive, tmp)
        dst = HERE / "Vendor"
        if dst.exists():
            if not (dst / ".echoel-staged").is_file() or dst.is_symlink():
                raise ValueError("Refusing to overwrite an unmanaged SDK folder")
            dst.rename(tmp / "old")
        (sdk / ".echoel-staged").write_text(DIGEST)
        sdk.rename(dst)
        print("Verified LinkKit 4.1, static arm64 device + simulator, SHA-256 " + DIGEST)


if __name__ == "__main__":
    main()
