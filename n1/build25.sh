#!/bin/bash
set -euo pipefail

# ImmortalWrt 25.12.x (APK) N1 rootfs 构建脚本
source shell/apk-custom-packages.sh
echo "第三方 APK 软件包: ${CUSTOM_PACKAGES:-<none>}"
echo "Building for profile: ${PROFILE:-generic}"
echo "Building for ROOTFS_PARTSIZE: ${ROOTFS_PARTSIZE:-1024}"
echo "INCLUDE_DOCKER=${INCLUDE_DOCKER:-yes}, INCLUDE_PROXY_SUITE=${INCLUDE_PROXY_SUITE:-no}"

# 确保 ImageBuilder 仅产出 N1 打包所需的 rootfs.tar.gz（关闭无用的 ext4/squashfs/qcow2/vmdk/efi 镜像以提速 10 倍）
if grep -q '^# CONFIG_TARGET_ROOTFS_TARGZ is not set' .config; then
    sed -i 's/^# CONFIG_TARGET_ROOTFS_TARGZ is not set/CONFIG_TARGET_ROOTFS_TARGZ=y/' .config
elif ! grep -q '^CONFIG_TARGET_ROOTFS_TARGZ=y' .config; then
    echo 'CONFIG_TARGET_ROOTFS_TARGZ=y' >> .config
fi
for opt in \
    CONFIG_TARGET_ROOTFS_EXT4FS \
    CONFIG_TARGET_ROOTFS_SQUASHFS \
    CONFIG_TARGET_ROOTFS_INITRAMFS \
    CONFIG_TARGET_ROOTFS_CPIOGZ \
    CONFIG_GRUB_IMAGES \
    CONFIG_GRUB_EFI_IMAGES \
    CONFIG_QCOW2_IMAGES \
    CONFIG_VMDK_IMAGES \
    CONFIG_VDI_IMAGES \
    CONFIG_ISO_IMAGES; do
    sed -i "s/^${opt}=y/# ${opt} is not set/" .config
done

mkdir -p /home/build/immortalwrt/packages

# 如有启用第三方 APK 插件，先同步并准备第三方包（注意 apk-prepare-packages.sh 会重置 packages 目录）
if [ -n "${CUSTOM_PACKAGES:-}" ]; then
    echo "🔄 正在同步第三方 APK 软件仓库..."
    git clone --depth=1 https://github.com/wukongdaily/apk.git /tmp/store-apk-repo
    mkdir -p /home/build/immortalwrt/extra-packages
    cp -r /tmp/store-apk-repo/run/arm64/* /home/build/immortalwrt/extra-packages/
    sh shell/apk-prepare-packages.sh
fi

# 下载最新晶晨宝盒 (luci-app-amlogic) APK 包（用于 N1 eMMC 写入与后续在线更新内核/固件）
echo "🔄 正在下载最新版 luci-app-amlogic APK..."
CURL_AUTH=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
    CURL_AUTH=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi
AMLOGIC_JSON=$(curl -fsSL --retry 3 "${CURL_AUTH[@]}" "https://api.github.com/repos/ophub/luci-app-amlogic/releases/latest")
AMLOGIC_APP_URL=$(echo "$AMLOGIC_JSON" | grep -oE 'https://[^"]+/luci-app-amlogic-[^"]+\.apk' | head -n1)
AMLOGIC_ZH_URL=$(echo "$AMLOGIC_JSON" | grep -oE 'https://[^"]+/luci-i18n-amlogic-zh-cn-[^"]+\.apk' | head -n1)
if [ -z "$AMLOGIC_APP_URL" ] || [ -z "$AMLOGIC_ZH_URL" ]; then
    echo "❌ 获取 luci-app-amlogic APK 下载地址失败"
    exit 1
fi
echo "  -> $AMLOGIC_APP_URL"
echo "  -> $AMLOGIC_ZH_URL"
curl -fsSL --retry 3 "$AMLOGIC_APP_URL" -o "/home/build/immortalwrt/packages/$(basename "$AMLOGIC_APP_URL")"
curl -fsSL --retry 3 "$AMLOGIC_ZH_URL" -o "/home/build/immortalwrt/packages/$(basename "$AMLOGIC_ZH_URL")"
ls -lah /home/build/immortalwrt/packages/

echo "查看 repositories 信息:"
cat repositories || true

# 组装 N1 25.12 固件包列表
PACKAGES=""
# 基础工具与 LanGate 透明代理依赖
PACKAGES="$PACKAGES curl fdisk ip-full socat ethtool ca-bundle ca-certificates openssh-sftp-server"
PACKAGES="$PACKAGES kmod-nft-tproxy kmod-nft-socket kmod-tun"
# N1 无线与晶晨宝盒所需 Perl 组件
PACKAGES="$PACKAGES kmod-brcmfmac wpad-basic-mbedtls iw iwinfo"
PACKAGES="$PACKAGES perlbase-base perlbase-file perlbase-time perlbase-utf8 perlbase-xsloader"
# LuCI 常用中文组件与主题
PACKAGES="$PACKAGES luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn luci-i18n-package-manager-zh-cn"
PACKAGES="$PACKAGES luci-i18n-diskman-zh-cn luci-i18n-ttyd-zh-cn"
PACKAGES="$PACKAGES luci-i18n-filemanager-zh-cn luci-i18n-filebrowser-go-zh-cn"
PACKAGES="$PACKAGES luci-theme-argon luci-app-argon-config luci-i18n-argon-config-zh-cn"
# N1 常用网络/服务插件（均来自 ImmortalWrt 25.12 官方源）
PACKAGES="$PACKAGES luci-i18n-banip-zh-cn luci-i18n-natmap-zh-cn luci-i18n-acme-zh-cn acme-acmesh-dnsapi luci-i18n-openlist-zh-cn"
# 晶晨宝盒（写入 eMMC 与在线换核必备）
PACKAGES="$PACKAGES luci-app-amlogic luci-i18n-amlogic-zh-cn"

# 可选 Docker 支持
if [ "${INCLUDE_DOCKER:-yes}" = "yes" ]; then
    PACKAGES="$PACKAGES luci-i18n-dockerman-zh-cn docker-compose"
    echo "✅ 已启用 Docker: luci-i18n-dockerman-zh-cn docker-compose"
fi

# 可选传统代理套件（默认关闭，配合 LanGate 保持精简）
if [ "${INCLUDE_PROXY_SUITE:-no}" = "yes" ]; then
    PACKAGES="$PACKAGES geoview xray-core hysteria luci-i18n-passwall-zh-cn luci-i18n-homeproxy-zh-cn"
    echo "✅ 已启用传统代理套件"
fi

# 合并第三方 APK 自定义包
if [ -n "${CUSTOM_PACKAGES:-}" ]; then
    PACKAGES="$PACKAGES $CUSTOM_PACKAGES"
fi

echo "$(date '+%Y-%m-%d %H:%M:%S') - Building N1 25.12 rootfs with packages:"
echo "$PACKAGES"

make image PROFILE="${PROFILE:-generic}" PACKAGES="$PACKAGES" FILES="/home/build/immortalwrt/files"

echo "$(date '+%Y-%m-%d %H:%M:%S') - Build completed successfully."
