"""Stage the official AMap iOS two-wheeler projection SDK for project-motoplay.yml."""

import argparse
import io
from pathlib import Path, PurePosixPath
import shutil
import tempfile
from urllib.parse import quote
from urllib.request import urlopen
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parent.parent
DESTINATION = ROOT / "build" / "motoplay-sdk"
SDK_URL = "https://a.amap.com/lbs/static/resource/" + quote(
    "高德两轮车行业包-iOS投屏11.3.350.zip"
)


def open_member(archive, prefix):
    names = [item.filename for item in archive.infolist()
             if PurePosixPath(item.filename).name.startswith(prefix)
             and not item.filename.startswith("__MACOSX/")]
    if len(names) != 1:
        raise ValueError(f"Expected one {prefix} archive, found {len(names)}")
    return ZipFile(io.BytesIO(archive.read(names[0])))


def extract_framework(archive, framework, destination):
    for entry in archive.infolist():
        parts = PurePosixPath(entry.filename).parts
        if not parts or parts[0] != framework:
            continue
        if ".." in parts:
            raise ValueError(f"Invalid framework path: {entry.filename}")
        target = destination.joinpath(*parts)
        if entry.is_dir():
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as source, target.open("wb") as output:
                shutil.copyfileobj(source, output)
    if not (destination / framework / Path(framework).stem).is_file():
        raise ValueError(f"Missing binary for {framework}")


def prepare(package):
    with tempfile.TemporaryDirectory() as temp, ZipFile(package) as outer:
        staged = Path(temp)
        with open_member(outer, "AMapFoundation-") as foundation:
            extract_framework(foundation, "AMapFoundationKit.framework", staged)
        with open_member(outer, "iOS导航SDK-") as navigation, \
                open_member(navigation, "AMap_iOS_Navi_Lib_") as library:
            extract_framework(library, "AMapNaviKit.framework", staged)
        with open_member(outer, "iOS息屏sdk_") as display, \
                open_member(display, "AMCMapKit_Lib_") as library:
            extract_framework(library, "AMCMapKit.framework", staged)
        shutil.copytree(staged, DESTINATION, dirs_exist_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path, nargs="?", help="Official SDK ZIP already downloaded")
    args = parser.parse_args()
    if args.package:
        prepare(args.package)
    else:
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp) / "amap.zip"
            with urlopen(SDK_URL, timeout=60) as source, archive.open("wb") as output:
                shutil.copyfileobj(source, output)
            prepare(archive)
    print(f"Prepared SDK at {DESTINATION}")


if __name__ == "__main__":
    main()
