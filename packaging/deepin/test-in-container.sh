#!/bin/sh
# Deepin 25.2 特供版：在干净的 Deepin 25.2 容器里把刚打好的 deb 真装一遍。
#
#   sh packaging/deepin/test-in-container.sh
#
# 跑 `packaging/linux/test-packages.sh apt`（终端版、桌面版互相顶替、升级、卸载、ldd 不缺库），
# 再单独装一次终端版跑 `miyu --version`、`miyu check`，并印出这台机器的 libc6 版本。
set -eu

. "$(dirname -- "$0")/lib.sh"

repo=$(repo_root "$0")
cd "$repo"
ensure_dpkg_admin

BASELINE="${MIYU_DEEPIN_GLIBC:-2.38}"
VERSION=$(read_version "$repo")
[ -n "${VERSION}" ] || fail "Cargo.toml 里读不到 version"
require_not_newer_than_baseline "$BASELINE"

[ -d target/deepin-packages/main ] || fail "没有 target/deepin-packages/main：先跑 build-in-container.sh"
[ -d target/deepin-packages/next ] || fail "没有 target/deepin-packages/next：先跑 build-in-container.sh"

echo "== 0. 这台机器的 libc6"
dpkg-query -W -f='libc6 ${Version}\n' libc6
apt-cache policy libc6 | sed -n '1,4p'

ensure_deepin_repo
apt-get update -qq

# apt-get 只把以 `/` 或 `./` 开头的参数当本地文件；test-packages.sh 里是直接拼 <目录>/<文件名>，给绝对路径。
main="${repo}/target/deepin-packages/main"
next="${repo}/target/deepin-packages/next"

echo "== 1. 系统包装一遍（test-packages.sh apt）"
sh packaging/linux/test-packages.sh apt "${main}" "${next}" "${VERSION}"

echo "== 2. 终端版 + miyu check"
core="${main}/miyu-core-${VERSION}-linux-x86_64.deb"
tui="${main}/miyu-tui-${VERSION}-linux-x86_64.deb"
meta="${main}/miyu-agent-${VERSION}-linux-any.deb"
apt-get install -y -qq "${core}" "${tui}" "${meta}"
[ "$(/usr/bin/miyu --version)" = "miyu ${VERSION}" ] || fail "miyu --version 不对：$(/usr/bin/miyu --version)"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"; apt-get purge -y -qq miyu-agent miyu-tui miyu-core >/dev/null 2>&1 || true' EXIT
MIYU_HOME="${tmp}" HOME="${tmp}" /usr/bin/miyu check
MIYU_HOME="${tmp}" HOME="${tmp}" /usr/bin/miyu core stop >/dev/null 2>&1 || true
echo "✓ Deepin ${BASELINE} 装机与冒烟通过"
