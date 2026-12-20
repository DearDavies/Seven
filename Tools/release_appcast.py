"""Build a staged Seven appcast with a full ZIP and verified same-arch Sparkle deltas."""

import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.parse import urlparse
import xml.etree.ElementTree as ET

NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
S = "{" + NS + "}"
ET.register_namespace("sparkle", NS)
RELEASES = "https://github.com/crismakes/Seven/releases"
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){1,2}")
SIGNATURE = re.compile(r"[A-Za-z0-9+/]{86}==")
EXPECTED_ARCHS = {
    "arm64": frozenset({"arm64"}),
    "x86_64": frozenset({"x86_64"}),
    "universal": frozenset({"arm64", "x86_64"}),
}


def run(*args):
    return subprocess.run(args, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def archive_name(version, arch):
    if arch not in EXPECTED_ARCHS:
        raise ValueError(f"不支持的架构：{arch}")
    return f"Seven-{version}.zip" if arch == "universal" else f"Seven-{version}-{arch}.zip"


def feed_suffix(arch):
    if arch not in EXPECTED_ARCHS:
        raise ValueError(f"不支持的架构：{arch}")
    return "/appcast.xml" if arch == "universal" else f"/appcast-{arch}.xml"


def verify(signer, archive, signature):
    if not SIGNATURE.fullmatch(signature):
        raise ValueError(f"{archive.name} 的 Sparkle 签名格式不正确。")
    run(*signer, "--verify", archive, signature)


def sign(signer, archive):
    signature = run(*signer, "-p", archive)
    verify(signer, archive, signature)
    return signature


def binary_archs(path):
    return frozenset(run("/usr/bin/xcrun", "lipo", "-archs", path).split())


def verify_archs(app, arch, label):
    expected = EXPECTED_ARCHS[arch]
    for relative in ("Contents/MacOS/Seven", "Contents/Frameworks/Sparkle.framework/Sparkle"):
        actual = binary_archs(app / relative)
        if actual != expected:
            raise ValueError(
                f"{label} 的 {relative} 架构为 {' '.join(sorted(actual))}，与目标 {arch} 不符。"
            )


def extract(archive, directory, version, build, arch, check_feed=True):
    run("/usr/bin/ditto", "-x", "-k", archive, directory)
    app = directory / "Seven.app"
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier"), info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")) != (
        "com.crissun.seven", version, build
    ):
        raise ValueError(f"{archive.name} 的应用标识、版本或构建号与更新源不符。")
    if check_feed:
        feed_url = info.get("SUFeedURL", "")
        if not isinstance(feed_url, str) or not feed_url.endswith(feed_suffix(arch)):
            raise ValueError(f"{archive.name} 的 SUFeedURL ({feed_url}) 与目标架构 {arch} 不符。")
    verify_archs(app, arch, archive.name)
    return app


def parse_feed(feed):
    tree = ET.parse(feed, parser=ET.XMLParser(target=ET.TreeBuilder(insert_comments=True)))
    channel = tree.find("channel")
    if channel is None:
        raise ValueError(f"{feed.name} 缺少 RSS channel。")
    previous = channel.findall("item")
    builds = [item.findtext(S + "version", "") for item in previous]
    if any(not re.fullmatch("[0-9]+", number) for number in builds) or len(set(builds)) != len(builds):
        raise ValueError(f"{feed.name} 存在无法解析或重复的构建号。")
    return tree, channel, previous, builds


def validate_release_version(feed, version, build, arch, reference_feeds=(),
                             forbid_populated_feeds=(), min_reference_build=None):
    if arch not in EXPECTED_ARCHS:
        raise ValueError(f"不支持的架构：{arch}")
    if not VERSION.fullmatch(version) or not re.fullmatch("[0-9]+", build):
        raise ValueError("新版本号或构建号无效。")
    if min_reference_build is not None and not reference_feeds:
        raise ValueError("指定了 --min-reference-build 但未提供 --reference-feed。")

    tree, channel, previous, builds = parse_feed(feed)
    new_build = int(build)
    if any(int(n) >= new_build for n in builds):
        raise ValueError(f"CFBundleVersion 必须大于 {feed.name} 中的所有已有构建号。")
    if any(item.findtext(S + "shortVersionString") == version for item in previous):
        raise ValueError(f"该版本已在 {feed.name} 中发布。")

    for ref in reference_feeds:
        _, _, ref_items, ref_builds = parse_feed(ref)
        if min_reference_build is not None and max((int(n) for n in ref_builds), default=0) < min_reference_build:
            raise ValueError(
                f"{ref.name} 尚未发布过渡版本（最高构建号须 >= {min_reference_build}），"
                "请先运行 ./Tools/release.sh --transition。"
            )
        if any(int(n) >= new_build for n in ref_builds):
            raise ValueError(f"CFBundleVersion 必须大于 {ref.name} 中的所有已有构建号，确保旧版迁移可升级。")
        if any(item.findtext(S + "shortVersionString") == version for item in ref_items):
            raise ValueError(f"该版本已在 {ref.name} 中发布。")

    for forbidden in forbid_populated_feeds:
        _, _, items, _ = parse_feed(forbidden)
        if items:
            raise ValueError(f"{forbidden.name} 已有分架构发布记录，不能再向通用源追加过渡版本。")

    return tree, channel, previous


def make_delta(source, history, target, archive, arch, binary_delta, signer, scratch):
    old_build = source.findtext(S + "version")
    old_version = source.findtext(S + "shortVersionString", "")
    if not VERSION.fullmatch(old_version):
        raise ValueError("历史版本号无效。")
    full = source.find("enclosure")
    if full is None:
        raise ValueError(f"历史版本 {old_version} 缺少完整包 enclosure。")

    expected_name = archive_name(old_version, arch)
    enclosure_name = Path(urlparse(full.get("url", "")).path).name
    if enclosure_name != expected_name:
        print(f"{old_version} 的历史包 {enclosure_name} 不属于 {arch} 架构，跳过增量。")
        return None

    base = history / f"v{old_version}" / expected_name
    if not base.is_file():
        print(f"缺少 {base.name}，该版本使用完整 ZIP。")
        return None

    # Authenticate a private copy against the original feed before unpacking.
    old_zip = scratch / base.name
    shutil.copyfile(base, old_zip)
    if full.get("length") != str(old_zip.stat().st_size):
        raise ValueError(f"{base.name} 与历史更新源中的完整包大小不符。")
    verify(signer, old_zip, full.get(S + "edSignature", ""))
    old = extract(old_zip, scratch / "old", old_version, old_build, arch, check_feed=False)
    framework = old / "Contents/Frameworks/Sparkle.framework"
    executable = (framework / "Sparkle").stat()
    resources = framework / "Resources"
    framework_build = int(plistlib.loads((resources / "Info.plist").read_bytes())["CFBundleVersion"])
    # Sparkle itself skips modified permissions. Delta format 4 requires Sparkle build 2041+.
    if stat.S_IMODE(executable.st_mode) != 0o755 or framework_build < 2041:
        print(f"{old_version} 的 Sparkle 权限或版本不支持此增量，使用完整 ZIP。")
        return None

    patch = scratch / f"{archive.stem}-from-{old_build}.delta"
    run(binary_delta, "create", "--version", "4", old, target, patch)
    # Match Sparkle's size policy: avoid a second download for marginal savings.
    if patch.stat().st_size * 8 > archive.stat().st_size * 7:
        print(f"{old_version} 的增量过大，使用完整 ZIP。")
        return None

    patched = scratch / "Seven.app"
    run(binary_delta, "apply", old, patched, patch)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", patched)
    run("/usr/bin/diff", "-qr", target, patched)
    attrs = enclosure(patch, sign(signer, patch))
    attrs[S + "deltaFrom"] = old_build
    attrs[S + "deltaFromSparkleExecutableSize"] = str(executable.st_size)
    locales = sorted(p.stem for p in resources.glob("*.lproj") if p.stem not in ("Base", "en"))
    if locales:
        attrs[S + "deltaFromSparkleLocales"] = ",".join(locales[:7])
    patch.rename(archive.parent / patch.name)
    print(f"{old_version} ({arch}) → {archive.stem} 增量 {attrs['length']} 字节")
    return attrs


def enclosure(path, signature):
    return {"url": path.name, S + "edSignature": signature, "length": str(path.stat().st_size),
            "type": "application/octet-stream"}


def generate(feed, output, history, archive, version, build, minimum_system, tools, signer,
             arch="universal", reference_feeds=(), forbid_populated_feeds=(), min_reference_build=None):
    tree, channel, previous = validate_release_version(
        feed, version, build, arch, reference_feeds=reference_feeds,
        forbid_populated_feeds=forbid_populated_feeds,
        min_reference_build=min_reference_build,
    )
    expected_archive = archive_name(version, arch)
    if archive.name != expected_archive:
        raise ValueError(f"归档文件名 {archive.name} 与目标 {expected_archive} 不符。")

    item = ET.Element("item")
    ET.SubElement(item, "title").text = f"Seven {version}"
    ET.SubElement(item, "link").text = f"{RELEASES}/tag/v{version}"
    ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc), usegmt=True)
    ET.SubElement(item, S + "version").text = build
    ET.SubElement(item, S + "shortVersionString").text = version
    ET.SubElement(item, S + "minimumSystemVersion").text = minimum_system

    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        target = extract(archive, Path(work) / "new", version, build, arch, check_feed=True)
        ET.SubElement(item, "enclosure", enclosure(archive, sign(signer, archive)))
        deltas = ET.Element(S + "deltas")
        for source in sorted(previous, key=lambda i: int(i.findtext(S + "version")), reverse=True)[:3]:
            with tempfile.TemporaryDirectory(dir=work) as scratch:
                attrs = make_delta(source, history, target, archive, arch, tools / "BinaryDelta",
                                   signer, Path(scratch))
                if attrs:
                    ET.SubElement(deltas, "enclosure", attrs)
        if len(deltas):
            item.append(deltas)

    for entry in item.iter("enclosure"):
        entry.set("url", f"{RELEASES}/download/v{version}/{entry.get('url')}")
    if previous:
        channel.insert(list(channel).index(previous[0]), item)
    else:
        channel.append(item)
    ET.indent(tree, space="  ")
    tree.write(output, encoding="utf-8", xml_declaration=True)


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Build or preflight a Seven Sparkle appcast.")
    parser.add_argument("--arch", required=True, choices=sorted(EXPECTED_ARCHS))
    parser.add_argument("--feed", required=True, type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--reference-feed", action="append", default=[], type=Path)
    parser.add_argument("--min-reference-build", type=int)
    parser.add_argument("--forbid-populated-feed", action="append", default=[], type=Path)
    parser.add_argument("--preflight", action="store_true")
    parser.add_argument("--minimum-system")
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--history", type=Path, default=Path("dist"))
    parser.add_argument("--tools", type=Path)
    parser.add_argument("--account")
    args = parser.parse_args(argv)
    if not args.preflight:
        missing = [name for name in ("minimum_system", "archive", "output", "tools", "account")
                   if getattr(args, name) is None]
        if missing:
            parser.error(f"非预检模式缺少参数：{', '.join(missing)}")
    return args


if __name__ == "__main__":
    args = parse_args(sys.argv[1:])
    try:
        if args.preflight:
            validate_release_version(
                args.feed, args.version, args.build, args.arch,
                reference_feeds=args.reference_feed,
                forbid_populated_feeds=args.forbid_populated_feed,
                min_reference_build=args.min_reference_build,
            )
        else:
            generate(
                args.feed, args.output, args.history, args.archive,
                args.version, args.build, args.minimum_system, args.tools,
                [args.tools / "sign_update", "--account", args.account],
                arch=args.arch,
                reference_feeds=args.reference_feed,
                forbid_populated_feeds=args.forbid_populated_feed,
                min_reference_build=args.min_reference_build,
            )
    except (OSError, ValueError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        sys.exit(f"生成更新源失败：{error}")
