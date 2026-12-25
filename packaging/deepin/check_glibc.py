#!/usr/bin/env python3
"""Deepin 特供版的 glibc 基线门禁（不依赖 `cargo xtask`，在 Deepin 25.2 容器里也能跑）。

    python3 packaging/deepin/check_glibc.py <基线> <路径>...

检查 `<路径>` 下的 ELF 文件（直接给文件、目录，或者 `.deb`、`.tar.gz` 包）：
  1. `readelf --version-info` 里每个版本需求（`Version needs section`）不高于 `<基线>`；
     如 `GLIBC_ABI_DT_RELR` 会要求 glibc 2.36 以上，基线低于 2.36 时也报；
  2. `.deb` 的 `Depends` 里 `libc6 (>= X)`、`libc.so.6(GLIBC_X)(64bit)` 不高于 `<基线>`。

任何一条超出就列出文件、成员和版本，退出码 1；全过印一段汇总。Deepin 25.2 的 libc6 是 2.38，
上游默认基线是 2.39：特供版必须用 Deepin 25.2 里的 glibc 编，这个脚本是发不发的闸。
"""

import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

GLIBC_NEED = re.compile(r"Name:\s*GLIBC_(\d+(?:\.\d+)+)")
GLIBC_ABI = re.compile(r"Name:\s*GLIBC_ABI_([A-Za-z0-9_]+)")
DEB_GLIBC_VERSION = re.compile(r"libc6\s*\(\s*>=\s*([0-9][0-9.]*)\s*\)")
DEB_GLIBC_SYMBOL = re.compile(r"libc\.so\.6\s*\(\s*GLIBC_([0-9][0-9.]*)\s*\)")


def version_tuple(text):
    return tuple(int(part) for part in text.split("."))


def elf_max_versions(path):
    """交回 (数值 GLIBC 版本集合, GLIBC_ABI_* 名字集合)；读不了的 ELF 报错。"""
    env = dict(os.environ, LC_ALL="C")
    done = subprocess.run(
        ["readelf", "--version-info", str(path)],
        capture_output=True,
        text=True,
        env=env,
    )
    if done.returncode != 0:
        raise RuntimeError(f"readelf 读不了 {path}：{done.stderr.strip()}")
    versions, abis = set(), set()
    section = None
    for line in done.stdout.splitlines():
        if line.startswith("Version needs section"):
            section = "needs"
            continue
        if line.startswith("Version definition section") or line.startswith(
            "Version symbols section"
        ):
            section = None
            continue
        if section != "needs":
            continue
        glibc = GLIBC_NEED.search(line)
        if glibc:
            versions.add(glibc.group(1))
        abi = GLIBC_ABI.search(line)
        if abi:
            abis.add(abi.group(1))
    return versions, abis


def is_elf(path):
    try:
        with open(path, "rb") as handle:
            return handle.read(4) == b"\x7fELF"
    except OSError:
        return False


class Report:
    def __init__(self, baseline):
        self.baseline = baseline
        self.base_tuple = version_tuple(baseline)
        self.elf_count = 0
        self.deb_count = 0
        self.max_glibc = None
        self.max_deb_glibc = None
        self.problems = []

    def note_glibc(self, where, versions, abis):
        self.elf_count += 1
        for version in sorted(versions, key=version_tuple):
            if self.max_glibc is None or version_tuple(version) > version_tuple(self.max_glibc):
                self.max_glibc = version
            if version_tuple(version) > self.base_tuple:
                self.problems.append(f"{where}：需要 GLIBC_{version}，基线是 {self.baseline}")
        for abi in sorted(abis):
            # GLIBC_ABI_DT_RELR 是 glibc 2.36 的东西，别的 ABI 名字出现就当要最新基线处理。
            if abi == "DT_RELR":
                if self.base_tuple < (2, 36):
                    self.problems.append(
                        f"{where}：需要 GLIBC_ABI_DT_RELR（glibc 2.36 起），基线是 {self.baseline}"
                    )
            else:
                self.problems.append(f"{where}：需要 GLIBC_ABI_{abi}，这个脚本不认识它")

    def scan_elf(self, path, where):
        if not is_elf(path):
            return
        versions, abis = elf_max_versions(path)
        self.note_glibc(where, versions, abis)

    def check_deb(self, path):
        self.deb_count += 1
        env = dict(os.environ, LC_ALL="C")
        done = subprocess.run(
            ["dpkg-deb", "-f", str(path), "Depends"],
            capture_output=True,
            text=True,
            env=env,
        )
        if done.returncode != 0:
            raise RuntimeError(f"dpkg-deb 读不了 {path}：{done.stderr.strip()}")
        depends = done.stdout.strip()
        for match in DEB_GLIBC_VERSION.finditer(depends):
            version = match.group(1)
            if version_tuple(version) > self.base_tuple:
                self.problems.append(
                    f"{path.name} 的 Depends 要 libc6 (>= {version})，基线是 {self.baseline}"
                )
            if self.max_deb_glibc is None or version_tuple(version) > version_tuple(self.max_deb_glibc):
                self.max_deb_glibc = version
        for match in DEB_GLIBC_SYMBOL.finditer(depends):
            version = match.group(1)
            if version_tuple(version) > self.base_tuple:
                self.problems.append(
                    f"{path.name} 的 Depends 要 GLIBC_{version}，基线是 {self.baseline}"
                )
            if self.max_deb_glibc is None or version_tuple(version) > version_tuple(self.max_deb_glibc):
                self.max_deb_glibc = version
        with tempfile.TemporaryDirectory(prefix="deepin-glibc-") as scratch:
            done = subprocess.run(
                ["dpkg-deb", "-x", str(path), scratch],
                capture_output=True,
                text=True,
                env=env,
            )
            if done.returncode != 0:
                raise RuntimeError(f"dpkg-deb 解不开 {path}：{done.stderr.strip()}")
            for root, _, files in os.walk(scratch):
                for name in sorted(files):
                    full = Path(root) / name
                    if full.is_symlink():
                        continue
                    member = full.relative_to(scratch)
                    self.scan_elf(full, f"{path.name}:{member}")

    def check_tar(self, path):
        with tempfile.TemporaryDirectory(prefix="deepin-glibc-") as scratch:
            try:
                archive = tarfile.open(path, "r:*")
            except (tarfile.TarError, OSError) as error:
                raise RuntimeError(f"解不开 {path}：{error}") from error
            with archive:
                for member in archive.getmembers():
                    if not member.isfile() or member.size < 4:
                        continue
                    handle = archive.extractfile(member)
                    if handle is None:
                        continue
                    head = handle.read(4)
                    if head != b"\x7fELF":
                        continue
                    out = Path(scratch) / "member"
                    with open(out, "wb") as target:
                        target.write(head)
                        shutil.copyfileobj(handle, target)
                    self.scan_elf(out, f"{path.name}:{member.name}")

    def check_path(self, path):
        if not path.exists():
            raise RuntimeError(f"没有 {path}")
        if path.suffix == ".deb":
            self.check_deb(path)
        elif path.suffix == ".gz" or path.name.endswith(".tar.xz"):
            self.check_tar(path)
        elif path.is_dir():
            for root, dirs, files in os.walk(path):
                dirs.sort()
                for name in sorted(files):
                    full = Path(root) / name
                    if full.is_symlink():
                        continue
                    if full.suffix == ".deb":
                        self.check_deb(full)
                    elif name.endswith(".tar.gz") or name.endswith(".tgz"):
                        self.check_tar(full)
                    elif full.suffix in (".rpm", ".zst", ".zip"):
                        continue
                    else:
                        self.scan_elf(full, f"{full.relative_to(path)}")
        else:
            self.scan_elf(path, str(path))

    def print(self):
        print(f"glibc 基线：{self.baseline}")
        print(f"  ELF 文件：{self.elf_count} 个，最大版本需求 GLIBC_{self.max_glibc or '无'}")
        print(
            f"  deb 包：{self.deb_count} 个，"
            f"依赖里 libc6 最高版本 {self.max_deb_glibc or '无'}"
        )
        if self.problems:
            print(f"✗ {len(self.problems)} 处超出 {self.baseline}：")
            for problem in self.problems:
                print(f"  - {problem}")
            return 1
        print(f"✓ 全部不高于 {self.baseline}")
        return 0


def main(argv):
    if len(argv) < 3:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        print("用法：python3 packaging/deepin/check_glibc.py <基线> <路径>...", file=sys.stderr)
        return 2
    baseline = argv[1]
    if not re.fullmatch(r"\d+(?:\.\d+)+", baseline):
        print(f"基线写法不对：{baseline}（要像 2.38）", file=sys.stderr)
        return 2
    report = Report(baseline)
    try:
        for item in argv[2:]:
            report.check_path(Path(item))
    except RuntimeError as error:
        print(f"✗ {error}", file=sys.stderr)
        return 2
    return report.print()


if __name__ == "__main__":
    sys.exit(main(sys.argv))
