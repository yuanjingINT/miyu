#!/bin/sh
# 把从 Deepin 25.2.0 ISO 解出来的根目录导成一个本地镜像，给 `packaging/deepin/build.sh` 用。
#
#   sh packaging/deepin/make-image.sh <deepin-rootfs 目录> [镜像名]
#
# 默认镜像名 localhost/deepin25:25.2。
set -eu

rootfs="${1:-}"
image="${2:-localhost/deepin25:25.2}"
[ -n "${rootfs}" ] || { echo "用法：sh packaging/deepin/make-image.sh <deepin-rootfs 目录> [镜像名]" >&2; exit 2; }
[ -d "${rootfs}/usr" ] || { echo "不是解开的 Deepin 根目录：${rootfs}" >&2; exit 2; }

if command -v podman >/dev/null 2>&1; then
  engine=podman
elif command -v docker >/dev/null 2>&1; then
  engine=docker
else
  echo "需要 podman 或 docker" >&2
  exit 1
fi

echo "导入 ${rootfs} -> ${image}（${engine}，约 15 GB，要几分钟）"
tar --numeric-owner -C "${rootfs}" -cf - . |
  "${engine}" import \
    --change 'CMD ["/bin/bash"]' \
    --change 'ENV LANG=C.UTF-8' \
    --change 'ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
    - "${image}"
echo "好了。现在跑：sh packaging/deepin/build.sh"
