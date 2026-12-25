# Deepin 特供版脚本共用的几样（故意只用 POSIX sh 和 Deepin 自带的东西：容器里没有 bash 也能 source）。
# 被 build-in-container.sh、test-in-container.sh source，别直接跑。

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# 仓库根（从脚本的位置往上两级）。
repo_root() {
  CDPATH= cd -- "$(dirname -- "$1")/../.." && pwd
}

# Cargo.toml 里 [workspace.package] 的 version。
read_version() {
  sed -n '/^\[workspace\.package\]/,/^\[/s/^version = "\(.*\)"$/\1/p' "$1/Cargo.toml"
}

# 当前 glibc 的版本（`getconf GNU_LIBC_VERSION` 的第二列，例如 2.38）。
current_glibc() {
  getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}'
}

# 确认这里编出来的程序不会要高于 baseline 的 glibc。在比基线新的系统上编（比如 Arch 的 glibc 2.44），
# 产物会带上更新版本的符号需求，必须当场停下，不能等装到 Deepin 上才发现。
require_not_newer_than_baseline() {
  baseline="$1"
  current=$(current_glibc)
  [ -n "${current}" ] || fail "读不到当前 glibc 版本（getconf GNU_LIBC_VERSION 没有输出）"
  dpkg --compare-versions "${current}" le "${baseline}" ||
    fail "当前 glibc 是 ${current}，高于 Deepin 特供版基线 ${baseline}：要在 Deepin 25.2（glibc 2.38）里编，别在更新的系统上编"
  echo "当前 glibc：${current}（基线 ${baseline}）"
}

# Deepin 的 live 根里 sources.list 是空的，只有 driver.list；官方 mirror 的源补上 crimson 那一行。
ensure_deepin_repo() {
  mirror="${DEEPIN_MIRROR:-}"
  if [ -n "${mirror}" ]; then
    case "${mirror}" in
      */) ;;
      *) mirror="${mirror}/" ;;
    esac
    # 指了镜像就把它落到 crimson 那一行上：官方镜像自带 community-packages.deepin.com，不换的话 apt 会走慢源。
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
      [ -f "${f}" ] || continue
      if grep -q 'crimson' "${f}"; then
        sed -i -E "s#^[[:space:]]*deb[[:space:]]+https?://[^[:space:]]+#deb ${mirror}#" "${f}"
      fi
    done
  fi
  if ! grep -Rqs 'crimson' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
    [ -n "${mirror}" ] || mirror="https://community-packages.deepin.com/deepin/beige/"
    printf 'deb %s crimson main commercial community\n' "${mirror}" >> /etc/apt/sources.list
  fi
}

# 装系统包（Deepin 25.2 的源里有才有；没有的让调用方处理）。
apt_install() {
  apt-get update -qq
  # shellcheck disable=SC2086
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@"
}

# Deepin 25 的 live 根把 dpkg 数据库放在 /usr/lib/dpkg/var，正常启动时由系统建好 /var/lib/dpkg；
# 容器里没跑 init，不补这个链接 `apt-get` 会报打不开 dpkg 锁。
ensure_dpkg_admin() {
  if [ ! -e /var/lib/dpkg ] && [ -d /usr/lib/dpkg/var ]; then
    ln -s /usr/lib/dpkg/var /var/lib/dpkg
  fi
}
