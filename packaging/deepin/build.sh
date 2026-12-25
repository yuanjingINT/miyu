#!/bin/sh
# Deepin 25.2 特供版：在宿主机上一键把 Deepin 25.2 容器开起来，编包、查符号、装一遍。
#
#   sh packaging/deepin/build.sh
#
# 环境变量：
#   DEEPIN_IMAGE   容器镜像（默认 localhost/deepin25:25.2；没有的话先读 README.md 或跑 make-image.sh）
#   DEEPIN_ROOTFS  给了且镜像不在时，先照 make-image.sh 导入这个解开的 Deepin 25.2 根目录
#   DEEPIN_ENGINE  强制 podman / docker
#   MIYU_DEEPIN_GLIBC  基线，默认 2.38（Deepin 25.2 的 libc6 版本）
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$repo"

image="${DEEPIN_IMAGE:-localhost/deepin25:25.2}"
if [ -n "${DEEPIN_ENGINE:-}" ]; then
  engine="${DEEPIN_ENGINE}"
elif command -v podman >/dev/null 2>&1; then
  engine=podman
elif command -v docker >/dev/null 2>&1; then
  engine=docker
else
  echo "需要 podman 或 docker" >&2
  exit 1
fi

if ! "${engine}" image inspect "${image}" >/dev/null 2>&1; then
  if [ -n "${DEEPIN_ROOTFS:-}" ] && [ -d "${DEEPIN_ROOTFS}" ]; then
    sh packaging/deepin/make-image.sh "${DEEPIN_ROOTFS}" "${image}"
  else
    echo "没有镜像 ${image}。" >&2
    echo "照 packaging/deepin/README.md 从 Deepin 25.2.0 ISO 解出根目录，再跑：" >&2
    echo "  sh packaging/deepin/make-image.sh <解开的根目录> ${image}" >&2
    exit 1
  fi
fi

# 缓存装在宿主机上：同一个镜像再跑不用重新下 Rust 和 crate。容器里是 root（rootless 时映射成当前用户），
# 所以目录权限和宿主机对得上。
# 仓库是 git worktree 时，`.git` 是一个指向主仓库 .git/worktrees/<名字> 的文件；容器里 /work 换了路径，
# 不把主仓库的 .git 按原路径挂进去，`git ls-files`（xtask dist 用它列 resources）会报 not a git repository。
# 普通检出不需要这一挂。
git_volume=""
if [ -f "${repo}/.git" ]; then
  common=$(git -C "${repo}" rev-parse --git-common-dir 2>/dev/null || true)
  case "${common}" in
    "") ;;
    /*) ;;
    *) common="${repo}/${common}" ;;
  esac
  if [ -n "${common}" ] && [ -d "${common}" ]; then
    git_volume="-v ${common}:${common}:ro"
  fi
fi

cache="${XDG_CACHE_HOME:-${HOME}/.cache}/miyu-deepin"
mkdir -p "${cache}/cargo" "${cache}/rustup" "${cache}/tools"
cargo_home="${MIYU_DEEPIN_CARGO_HOME:-${cache}/cargo}"

echo "== 容器 1/2：编包 + 查包（${image}）"
# shellcheck disable=SC2086
"${engine}" run --rm --network=host ${git_volume} \
  -v "${repo}:/work" \
  -v "${cargo_home}:/root/.cargo" \
  -v "${cache}/rustup:/root/.rustup" \
  -v "${cache}/tools:/root/.local/share/miyu-deepin-tools" \
  -e "RUSTUP_DIST_SERVER=${RUSTUP_DIST_SERVER:-}" \
  -e "RUSTUP_UPDATE_ROOT=${RUSTUP_UPDATE_ROOT:-}" \
  -e "GITHUB_PROXY=${GITHUB_PROXY:-}" \
  -e "DEEPIN_MIRROR=${DEEPIN_MIRROR:-}" \
  -w /work \
  "${image}" \
  /bin/sh packaging/deepin/build-in-container.sh

echo "== 容器 2/2：干净容器里装一遍（${image}）"
"${engine}" run --rm --network=host \
  -v "${repo}:/work" \
  -e "DEEPIN_MIRROR=${DEEPIN_MIRROR:-}" \
  -w /work \
  "${image}" \
  /bin/sh packaging/deepin/test-in-container.sh

echo "== 完成：target/deepin-packages/main"
ls -1 target/deepin-packages/main/*.deb
