# Deepin 25.2 特供版

这是 [miyu](../../README.md) 的 Deepin 特供分支（`deepin/25.2`）：用 Deepin 25.2 自己的 glibc 2.38 编出来的
deb / 发行包，能直接装在 Deepin 25.2 上；上游默认产物（Ubuntu 24.04，glibc 2.39 基线）和行为不变。

## 为什么要有这一版

- Deepin 25.2.0（ISO 快照 2026-07-06）自带 `libc6 2.38-6deepin24`；Deepin 25 官方仓库当前最新也只有
  `libc6 2.38-6deepin31`，没有 2.39 可升。
- 上游 Linux 发行包按设计 12 照 glibc 2.39（Ubuntu 24.04）构建；`packaging/linux/nfpm/*.yaml` 里写死
  `libc6 (>= 2.39)`、`libc.so.6(GLIBC_2.39)(64bit)`，二进制里有 `GLIBC_2.39` 的版本需求（来自 Rust 标准库的
  `pidfd_spawnp` / `pidfd_getpid` 两个弱符号，运行时没有它们会走回退路径，但动态链接器仍会认版本需求）。
- 所以 Deepin 25.2 上 `apt` 会以「依赖不满足 libc6」拒绝安装；就算 `--force-depends` 装进去，用 Deepin 的
  glibc 2.38 起也会报 `version 'GLIBC_2.39' not found`。不能也不该去强升/替换系统的 glibc。

## 这一版改了什么（隔离边界）

Deepin 相关改动都集中在下面这些文件和占位里，上游代码尽量不碰：

| 文件 | 改动 |
|---|---|
| `packaging/linux/nfpm/*.yaml` | glibc 版本从写死 `2.39` 改成占位 `@GLIBC@`；上游不传 `--glibc` 时仍填 `2.39`，逐字节不变 |
| `xtask/src/linux_packages.rs`（及 `tests.rs`） | 新增 `--glibc <版本>` 选项（默认 `2.39`），把 `@GLIBC@` 填进 nfpm 模板；校验写法是数字点数字 |
| `packaging/deepin/` | 镜像、构建、装机测试、glibc 基线门禁、本文档 |
| `.github/workflows/deepin-packages.yml` | Deepin 专用 CI：构建、符号门禁、装机测试（上游工作流不动） |

`deepin/25.2` 从 `origin/main` 切出，两个默认值（`--glibc` 不传 = `2.39`、沿用原有模板文本）保证上游 CI 和产物
不会变。

## 怎么构建

### 1. 准备 Deepin 25.2 容器镜像（只需一次）

用 Deepin 25.2.0 的 ISO 取它的根文件系统（约 15 GB）：

```sh
# ISO 路径换成你手里的 deepin-desktop-community-25.2.0-amd64.iso
xorriso -indev deepin-desktop-community-25.2.0-amd64.iso \
  -osirrox on -extract /live/filesystem.squashfs /tmp/deepin-rootfs.squashfs
unsquashfs -d ~/deepin-rootfs /tmp/deepin-rootfs.squashfs
sh packaging/deepin/make-image.sh ~/deepin-rootfs          # 导入为 localhost/deepin25:25.2
```

也可以把 `DEEPIN_ROOTFS=~/deepin-rootfs` 交给 `build.sh`，镜像不在时它会自己调用 `make-image.sh`。
CI（`.github/workflows/deepin-packages.yml`）不用从 ISO 造大镜像，直接用官方容器镜像
`linuxdeepin/deepin:crimson`：实测是 Deepin 25 / glibc 2.38，带 apt、dpkg、bash，没有 git、python3
（`build-in-container.sh` 会从 crimson 源装上）。

### 2. 一键构建 + 验证

```sh
sh packaging/deepin/build.sh
```

它在两个干净的 Deepin 25.2 容器里依次做：

1. **构建容器**（`build-in-container.sh`）：装工具、装 Rust 1.97.0（`rust-toolchain.toml` 钉的版本）、
   拉 nfpm 2.49.0（核哈希）、`cargo xtask dist --target linux-x86_64`（有 `qemu-user` 就照上游流程排函数，
   没有会明说并改用 `--no-order`）、`cargo xtask dist-check` 逐个查包、`cargo xtask linux-packages … --glibc 2.38`
   打 `main` 与升级测试用的 `next` 两套 deb/rpm，最后跑 `packaging/deepin/check_glibc.py 2.38`。
2. **装机容器**（`test-in-container.sh`）：跑上游 `packaging/linux/test-packages.sh apt`（终端版、桌面版互相
   替换、只装核心、升级、卸载、ldd 不缺库），再装一次终端版跑 `miyu --version`、`miyu check`。

产物在 `target/deepin-packages/main/`（`.deb`、`.rpm`、`pacman/` 的 PKGBUILD）和 `target/deepin-packages/next/`。

国内网络慢时可以指镜像/代理（都是可选环境变量）：

```sh
DEEPIN_MIRROR=https://mirrors.bfsu.edu.cn/deepin/beige/ \
RUSTUP_DIST_SERVER=https://mirrors.ustc.edu.cn/rust-static \
RUSTUP_UPDATE_ROOT=https://mirrors.ustc.edu.cn/rust-static/rustup \
GITHUB_PROXY=https://gh-proxy.org \
MIYU_DEEPIN_CARGO_HOME=~/.cache/miyu-deepin/cargo \
sh packaging/deepin/build.sh
```

`MIYU_DEEPIN_CARGO_HOME` 可以指到已经有 cargo 缓存的 `~/.cargo`（或它的副本），省得重新下 crate。
`GITHUB_PROXY` 会同时用于 nfpm 下载、三个头的 `git clone`/`cargo` 的 git 依赖；遇到代理回
`429 Too Many Requests`，等一分钟重跑即可。

### 3. 发出去的文件

`target/deepin-packages/main/` 里的 deb 直接装：

```sh
sudo apt-get install ./miyu-core-<版本>-linux-x86_64.deb \
  ./miyu-tui-<版本>-linux-x86_64.deb ./miyu-agent-<版本>-linux-x86_64.deb
# 或者桌面版：
sudo apt-get install ./miyu-agent-desktop-<版本>-linux-x86_64.deb
```

## 门禁与测试

- `packaging/deepin/check_glibc.py <基线> <路径>...`：对 tar.gz、deb、目录里的每个 ELF 跑
  `readelf --version-info`，`Version needs section` 里最大 GLIBC 版本不得高于基线（`GLIBC_ABI_DT_RELR` 要
  基线 ≥ 2.36）；同时检查每个 deb 的 `Depends` 里 `libc6 (>= X)`、`libc.so.6(GLIBC_X)` 不高于基线。
  任何一条超出退出码 1。`build-in-container.sh` 每次构建都会跑它。
- `xtask` 单元测试：`cargo test -p xtask linux_packages` 覆盖默认填 2.39、`--glibc 2.38` 填 2.38、
  非法写法报错。
- `packaging/deepin/test-in-container.sh` 跑上游装机测试并加 `miyu check` 冒烟。

## 和上游同步

`deepin/25.2` 是「跟上游同步」的分支，不是分家：

```sh
git fetch origin main
git rebase origin/main
cargo test -p xtask linux_packages     # 先在宿主机跑轻的门禁
sh packaging/deepin/build.sh           # 重新用 Deepin 25.2 容器编、查符号、装机
git push --force-with-lease fork deepin/25.2
```

- 冲突只该出现在 `packaging/linux/nfpm/*.yaml`（`@GLIBC@` 占位）、`xtask/src/linux_packages.rs` /
  `tests.rs`（`--glibc` 参数）和 `.github/workflows/deepin-packages.yml`；都属这一版维护，冲突由这一版解，
  不许把 `packaging/deepin/` 之外的业务代码改成 Deepin 专用。
- 上游改了 glibc 基线、nfpm 模板字段或 `linux-packages` 参数时，rebase 后必须重跑 `build.sh`；符号门禁
  和装机测试都过才算跟上。
- 上游版本号（`Cargo.toml` 的 `version`）改了以后同样 rebase、重打；`target/deepin-packages/` 里的文件
  名会跟着变。

## 版本号与已知限制

- **版本号**沿用上游的 `<年>.<月>.<序号>`（例如 `2026.12.0`），`miyu --version` 与上游同版一致，方便对照；
  特供身份由分支、产物目录和本文件区分，不加 deb 后缀。
- **`miyu upgrade` 指向上游 `miyu-agent/miyu` 的发行页**：同版时它会说已是最新，不会动；上游出了更新版
  时它会去装上游 deb，而那个包要 `libc6 >= 2.39`，`apt` 会拒绝，不会破坏系统，但会报依赖不满足。Deepin
  上升级请重新下载这一分支打出的 deb 覆盖安装（上游发版后 rebase 重打）；如果以后要让 `miyu upgrade`
  认这个分支的发行页，再单独改 `crates/miyu-cli/src/upgrade/found.rs`，那是另一处需要评审的差异。
- **只打/验了 x86_64**：`linux-packages` 为 x86_64 生成包；aarch64 的 Deepin 环境未验证。
- **未在真机 Deepin 桌面上跑 GUI**：容器里的装机、`miyu check`、`ldd`、包替换/升级/卸载已验证；
  托盘和网页界面在真实 Deepin 桌面的显示/沙盒交互未验。
- **函数排序**：构建容器里装了 `qemu-user` 就照上游流程排；没有则用 `--no-order`（脚本会明说）。不影响
  功能，只是少了这项性能优化。

## 验收记录

2026-12-25，用 Deepin 25.2.0 ISO 解出的根文件系统导入 `localhost/deepin25:25.2` 实跑：

**构建与符号门禁**（`packaging/deepin/build-in-container.sh`）：
- 环境：Deepin 25.2，起始 `libc6 2.38-6deepin24`（装工具时源里升到 `2.38-6deepin31`，仍是 2.38）；
  Rust 1.97.0；nfpm 2.49.0。
- `cargo xtask dist --target linux-x86_64`：编核心（含 QEMU 排函数）、终端、网页、托盘；核心录清单
  42464 个函数里排进 9498 个，带终端重新录时核心 15878 个、终端 2251 个；6 份 `dist-check` 全部
  `查包：没有问题`。
- `cargo xtask linux-packages v2026.12.0 … --glibc 2.38`：main 与 next 各 6 个 deb、6 个 rpm、6 份 PKGBUILD。
- `check_glibc.py 2.38`：

  ```
  glibc 基线：2.38
    ELF 文件：52 个，最大版本需求 GLIBC_2.35
    deb 包：12 个，依赖里 libc6 最高版本 2.38
  ✓ 全部不高于 2.38
  ```

  `GLIBC_ABI_DT_RELR` 要求 glibc ≥ 2.36，Deepin 25.2 的 2.38 满足；deb 依赖写作 `libc6 (>= 2.38)`。
- 抽查：`dpkg-deb -f miyu-core-2026.12.0-linux-x86_64.deb Depends` → `libc6 (>= 2.38), libgcc-s1`；
  `miyu-agent-desktop-2026.12.0-linux-x86_64.deb` → `libc6 (>= 2.38), libgcc-s1, libgtk-3-0`。

**真实安装与冒烟**（另起干净的 `localhost/deepin25:25.2` 容器，`libc6 2.38-6deepin24`，
`packaging/deepin/test-in-container.sh`）：
- `packaging/linux/test-packages.sh apt` 六步全过：终端 → 桌面替换终端 → 全卸 → 先桌面后终端 → 只装核心 →
  升级到 next（`2026.12.0 -> 2026.12.0.1`），`ldd` 不缺库，`miyu --version` 报 `miyu 2026.12.0`，
  输出 `apt x86_64: all package checks passed`。
- 只装终端版后跑 `miyu check` → `no problems`，最后输出 `✓ Deepin 2.38 装机与冒烟通过`。
- 装机容器里 Deepin 的 lastore 钩子会多印几行 `syslog is not available` / `E: lstat /lastore/override/…`
  噪音，但每次 `apt-get` 退出码都是 0，不影响安装与检查。

**`build.sh` 端到端（官方镜像，CI 同款）**：用 `linuxdeepin/deepin:crimson`（本地经
`docker.1ms.run` 镜像拉取；`libc6 2.38-6deepin21`）跑 `packaging/deepin/build.sh`，两个容器全过：
门禁同样输出 `52 个 ELF / 最大 GLIBC_2.35 / 12 个 deb / libc6 最高 2.38`，装机容器输出
`apt x86_64: all package checks passed`、`no problems`、`✓ Deepin 2.38 装机与冒烟通过`。
`deepin-packages.yml` 就是在这个镜像上跑这两步。

**未验证 / 限制**：真实 Deepin 桌面上的 GUI 托盘/网页显示、aarch64、`miyu upgrade` 指向分支 Release；
`deepin-packages.yml` 在 GitHub 托管 runner 上的实际运行结果待推送后看。
