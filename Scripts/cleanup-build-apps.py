#!/usr/bin/env python3
"""Retire only PDFern bundles from known, obsolete build layouts."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys

BUILD = Path(__file__).resolve().parents[1] / ".build"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Deliberately exclude the active Xcode, XcodeTests and Xcode-evaluation trees.
# Match the whole path, including the six-character mktemp suffix.
TEMP = r"\.[a-zA-Z0-9]{6}"
VERSION = r"\d+\.\d+\.\d+"
OBSOLETE = re.compile(
    rf"(?:installer|save-installer|save-fixed|updater-test|distribution|verify-zip){TEMP}/(?:install/)?PDFern\.app"
    rf"|install{TEMP}/PDFern-{VERSION}\.app"
    rf"|verify(?:-\d+)?{TEMP}/(?:zip|archive)/PDFern\.app"
    r"|(?:Distribution|QA|Xcode-Release-Check)/Build/Products/Release/PDFern\.app"
    rf"|(?:package-(?:\d+|check)|public|review|readme){TEMP}/(?:src/)?(?:\.build/)?"
    rf"(?:zip|archive|unpacked|rollback-{VERSION}|unzip{TEMP}|verify{TEMP}/archive|installer{TEMP}"
    r"|(?:(?:Xcode(?:-evaluation)?|Tests)/)?Build/Products/(?:Debug|Release))/PDFern\.app"
)


def candidates():
    if BUILD.is_symlink() or BUILD.is_mount():
        raise SystemExit("Refusing a linked or mounted .build directory")
    for directory, folders, _ in os.walk(BUILD):
        for name in folders.copy():
            path = Path(directory, name)
            if path.is_symlink() or path.is_mount():
                folders.remove(name)
            elif name.endswith(".app"):
                folders.remove(name)
                if OBSOLETE.fullmatch(str(path.relative_to(BUILD))):
                    yield path
            elif path.parent == BUILD and name in {"toolchain", "modules", "Xcode", "XcodeTests", "Xcode-evaluation"}:
                folders.remove(name)


# Old PDFern and its embedded test host have a small, known payload. Leave
# unexpected files (including archives, source or signing material) for review.
PAYLOAD = re.compile(
    r"Contents/(?:Info\.plist|PkgInfo|_CodeSignature/CodeResources|MacOS/(?:PDFern|PDFern\.debug\.dylib|__preview\.dylib)"
    r"|Resources/(?:AppIcon\.icns|Notices\.txt|PDFern\.png|Sparkle-LICENSE\.txt)"
    r"|PlugIns/PDFernTests\.xctest/Contents/(?:Info\.plist|MacOS/PDFernTests|_CodeSignature/CodeResources"
    r"|Resources/Northbank-(?:Form|Scan)\.pdf))"
)
SPARKLE = Path("Contents/Frameworks/Sparkle.framework/Versions/B")
UPDATER = SPARKLE / "Updater.app"


def check_payload(app):
    for item in app.rglob("*"):
        path = item.relative_to(app)
        if item.is_symlink():
            if SPARKLE.parent.parent not in path.parents:
                raise ValueError(f"unexpected link: {path}")
            continue  # rmtree unlinks Sparkle framework links without following them.
        if item.is_mount():
            raise ValueError("mounted content")
        if item.is_dir():
            if item.suffix.lower() == ".app":
                info = item / "Contents/Info.plist"
                if path != UPDATER or info.resolve(strict=True) != info:
                    raise ValueError("unexpected nested app")
                with info.open("rb") as file:
                    updater = plistlib.load(file)
                    if not isinstance(updater, dict) or updater.get("CFBundleIdentifier") != "org.sparkle-project.Sparkle.Updater":
                        raise ValueError("unexpected updater identity")
            continue
        if item.name == ".DS_Store" or PAYLOAD.fullmatch(str(path)):
            continue
        if SPARKLE in path.parents and (
            item.suffix in {".strings", ".h", ".plist", ".nib", ".modulemap", ".css"}
            or item.name in {"Autoupdate", "CodeResources", "Downloader", "Installer", "PkgInfo", "Sparkle", "Updater"}
        ):
            continue
        raise ValueError(f"unexpected file: {path}")


def inspect(app):
    if app.resolve(strict=True) != app or app.stat().st_dev != BUILD.stat().st_dev:
        raise ValueError("linked or mounted path")
    info = app / "Contents/Info.plist"
    if info.resolve(strict=True) != info or not info.is_file():
        raise ValueError("unexpected Info.plist")
    with info.open("rb") as file:
        metadata = plistlib.load(file)
    identifier = "com.kverde.PDFern.Smoke" if app.relative_to(BUILD).parts[0] == "QA" else "com.kverde.PDFern"
    if (not isinstance(metadata, dict)
            or metadata.get("CFBundleIdentifier") != identifier
            or metadata.get("CFBundlePackageType") != "APPL"
            or metadata.get("CFBundleExecutable") != "PDFern"):
        raise ValueError("unexpected application identity")
    check_payload(app)
    return metadata["CFBundleShortVersionString"]


def unregister(app):
    result = subprocess.run([LSREGISTER, "-u", str(app)], capture_output=True, text=True)
    # kLSApplicationNotFoundErr means this path has no registration to remove.
    missing = f"failed to scan {app}: -10814"
    if result.returncode == 1 and result.stderr.strip() in {missing, missing + "\n from spotlight"}:
        return
    if result.returncode:
        raise OSError(result.stderr.strip() or f"lsregister exited with {result.returncode}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--dry-run", action="store_true", help="preview only (default)")
    action.add_argument("--remove", action="store_true", help="unregister and remove the listed bundles")
    args = parser.parse_args()
    count = skipped = 0
    for app in sorted(candidates()):
        relative = app.relative_to(BUILD.parent)
        try:
            version = inspect(app)
            if args.remove:
                unregister(app)
                shutil.rmtree(app)
            print(f"{'Removed' if args.remove else 'Would unregister and remove'} {version}  {relative}")
            count += 1
        except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
            print(f"Skipped {relative}: {error}", file=sys.stderr)
            skipped += 1
    print(f"{'Removed' if args.remove else 'Dry run'}: {count} bundles, {skipped} errors")
    return int(skipped > 0)


if __name__ == "__main__":
    sys.exit(main())
