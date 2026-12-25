#!/bin/sh
# Deepin 25.2 特供版：在 Deepin 25.2（glibc 2.38）容器里把发行包、系统包打出来，并查一遍。
#
#   sh packaging/deepin/build-in-container.sh
#
# 只在 Deepin 25.2 环境里跑（通常是 `packaging/deepin/build.sh` 开的本地 podman 容器）。脚本会：
#   1. 补 Deepin crimson 源、装编译要的工具（git、GTK 3 开发包、qemu-user 等）；
#   2. 装 rustup 的 1.97.0（仓库 rust-toolchain.toml 钉的）；
#   3. `cargo xtask dist --target linux-x86_64`（有 qemu-user 就照上游流程排函数，没有就用 `--no-order`，
#      会明说；排函数只是性能优化，不改功能）；
#   4. `cargo xtask dist-check` 逐个查包；
#   5. `cargo xtask linux-packages … --glibc 2.38` 打 deb、rpm（main 与升级测试用的 next 两套）；
#   6. `packaging/deepin/check_glibc.py 2.38` 证明没有高于 2.38 的 glibc 需求、deb 依赖也对。
#
# 输出在仓库的 target/deepin-packages/main、target/deepin-packages/next。
set -eu

. "$(dirname -- "$0")/lib.sh"

repo=$(repo_root "$0")
cd "$repo"
ensure_dpkg_admin

BASELINE="${MIYU_DEEPIN_GLIBC:-2.38}"
VERSION=$(read_version "$repo")
[ -n "${VERSION}" ] || fail "Cargo.toml 里读不到 version"
require_not_newer_than_baseline "$BASELINE"

echo "== 1. 装编译工具（Deepin 25.2 源）"
ensure_deepin_repo
apt_install \
  ca-certificates curl git python3 pkg-config binutils make gcc g++ libc6-dev libgtk-3-dev

if apt-cache show qemu-user >/dev/null 2>&1; then
  apt_install qemu-user
else
  echo "提示：Deepin 源里没有 qemu-user，稍后用 --no-order 编"
fi

# /work 是从宿主机挂进来的：GitHub 托管 runner 上用 docker 跑容器时，宿主的 checkout 属于 runner 用户（uid 不走
# root），容器里的 git 会报 `dubious ownership in repository at '/work'`。装完 git 之后、第一次用 git 之前，
# 只给这棵检出加 safe.directory，写进容器里的全局 git 配置，不碰宿主机，也不影响别的目录。
git config --file "${HOME}/.gitconfig" --add safe.directory "${repo}"

echo "== 2. Rust 1.97.0"
export PATH="$HOME/.cargo/bin:$PATH"
if ! command -v cargo >/dev/null 2>&1; then
  # 国内网络可以设 RUSTUP_DIST_SERVER / RUSTUP_UPDATE_ROOT 指向镜像（见 README.md）。
  curl --proto '=https' --tlsv1.2 -fsSL \
    "${RUSTUP_UPDATE_ROOT:-https://static.rust-lang.org/rustup}/dist/x86_64-unknown-linux-gnu/rustup-init" \
    -o /tmp/rustup-init
  chmod +x /tmp/rustup-init
  /tmp/rustup-init -y --default-toolchain 1.97.0 --profile minimal --no-modify-path
  rm -f /tmp/rustup-init
fi
if [ -n "${GITHUB_PROXY:-}" ]; then
  # 托盘、终端、网页的 Cargo.toml 里有指向 GitHub 的 git 依赖；走代理能快很多。
  # 用 --file 直接写全局配置，别让 git 在 worktree（.git 指向的路径容器里没挂）里先找仓库。
  git config --file "${HOME}/.gitconfig" --add \
    url."${GITHUB_PROXY}/https://github.com/".insteadOf "https://github.com/"
  export CARGO_NET_GIT_FETCH_WITH_CLI=true
fi
# 仓库的 rust-toolchain.toml 还要 rustfmt、clippy；装上省得 cargo 进来时再问。
rustup component add rustfmt clippy --toolchain 1.97.0
cargo --version
rustc --version

echo "== 3. nfpm 2.49.0（核哈希，同 linux-packages.yml）"
NFPM_DIR="${HOME}/.local/share/miyu-deepin-tools"
NFPM="${NFPM_DIR}/nfpm"
if [ ! -x "${NFPM}" ]; then
  mkdir -p "${NFPM_DIR}"
  curl -fsSL -o /tmp/nfpm.tar.gz \
    "${GITHUB_PROXY:+${GITHUB_PROXY}/}https://github.com/goreleaser/nfpm/releases/download/v2.49.0/nfpm_2.49.0_Linux_x86_64.tar.gz"
  printf '%s  %s\n' \
    2afaa5ffb5e3493402e31e7c67a5a1fb42133e3f66fc315ca0051934125561c7 /tmp/nfpm.tar.gz |
    sha256sum -c -
  tar -xzf /tmp/nfpm.tar.gz -C "${NFPM_DIR}" nfpm
  rm -f /tmp/nfpm.tar.gz
fi
"${NFPM}" --version

echo "== 4. 编发行包、查包"
if command -v qemu-x86_64 >/dev/null 2>&1; then
  cargo xtask dist --target linux-x86_64
else
  echo "提示：PATH 里没有 qemu-x86_64，使用 --no-order（不做函数排序；功能不变，性能优化这一项缺席）"
  cargo xtask dist --target linux-x86_64 --no-order
fi

for archive in \
  "target/dist/miyu-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/miyu-core-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/tui-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/webui-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/miyu-applet-${VERSION}-linux-x86_64.tar.gz"; do
  [ -f "${archive}" ] || fail "没打出来 ${archive}"
  cargo xtask dist-check "${archive}"
done
cargo xtask dist-check target/dist/stage/desktop-linux-x86_64

echo "== 5. 打系统包（--glibc ${BASELINE}）"
rm -rf target/deepin-packages
mkdir -p target/deepin-packages
cargo xtask linux-packages "v${VERSION}" --dist target/dist \
  --out target/deepin-packages/main --nfpm "${NFPM}" --glibc "${BASELINE}"
cargo xtask linux-packages "v${VERSION}" --dist target/dist \
  --out target/deepin-packages/next --nfpm "${NFPM}" --glibc "${BASELINE}" --next

echo "== 6. 符号和依赖门禁"
python3 packaging/deepin/check_glibc.py "${BASELINE}" \
  "target/dist/miyu-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/miyu-core-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/tui-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/webui-${VERSION}-linux-x86_64.tar.gz" \
  "target/dist/miyu-applet-${VERSION}-linux-x86_64.tar.gz" \
  target/deepin-packages/main target/deepin-packages/next

echo "== 打好了：target/deepin-packages/main（版本 ${VERSION}，glibc 基线 ${BASELINE}）"
ls -1 target/deepin-packages/main/*.deb
