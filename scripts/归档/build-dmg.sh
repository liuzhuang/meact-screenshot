#!/bin/bash
# ============================================================
# macOS DMG 打包脚本
# 用于创建未签名的 DMG 安装包
# ============================================================

set -e

# 配置
APP_NAME="ScreenshotApp"
XCODE_PROJECT="ScreenshotApp/ScreenshotApp.xcodeproj"
SCHEME="ScreenshotApp"
BASE_BUILD_DIR="../build/macos"
INSTALL_MD="../docs/安装说明.md"

# 架构列表
ARCHS=("arm64" "x86_64")

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
echo_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
echo_error() { echo -e "${RED}[ERROR]${NC} $1"; }

clean_build() {
    echo_info "清理旧的构建目录 ${BASE_BUILD_DIR}..."
    rm -rf "${BASE_BUILD_DIR}"
    mkdir -p "${BASE_BUILD_DIR}"
}

build_app() {
    local arch=$1
    local build_path="${BASE_BUILD_DIR}/${arch}"

    echo_info "正在为 ${arch} 架构构建 Release 版本..."

    xcodebuild -project "${XCODE_PROJECT}" \
               -scheme "${SCHEME}" \
               -configuration Release \
               -derivedDataPath "${build_path}" \
               -arch "${arch}" \
               -quiet \
               CODE_SIGN_IDENTITY="-" \
               CODE_SIGNING_REQUIRED=NO \
               CODE_SIGNING_ALLOWED=NO

    if [ $? -eq 0 ]; then
        echo_info "${arch} 构建成功!"
    else
        echo_error "${arch} 构建失败!"
        exit 1
    fi
}

find_app_path() {
    local arch=$1
    local build_path="${BASE_BUILD_DIR}/${arch}"
    local app_path=$(find "${build_path}" -name "${APP_NAME}.app" -type d | head -1)

    if [ -z "${app_path}" ]; then
        echo_error "未找到 ${arch} 的构建产物 ${APP_NAME}.app"
        exit 1
    fi
    echo "${app_path}"
}

create_dmg() {
    local arch=$1
    local app_path=$2
    local dmg_name="${APP_NAME}_${arch}.dmg"
    local volume_name="${APP_NAME} ${arch}"
    local dmg_path="${BASE_BUILD_DIR}/${dmg_name}"
    local bg_img="dmg_background.png"

    echo_info "正在为 ${arch} 创建 DMG: ${dmg_name}..."

    # 检查是否安装了 create-dmg
    if command -v create-dmg >/dev/null 2>&1; then
        echo_info "检测到 create-dmg，将生成美化界面..."

        # 删除旧的 DMG 否则 create-dmg 会报错
        rm -f "${dmg_path}"

        create-dmg \
          --volname "${volume_name}" \
          --background "${bg_img}" \
          --window-pos 200 120 \
          --window-size 600 400 \
          --icon-size 100 \
          --icon "${APP_NAME}.app" 150 200 \
          --hide-extension "${APP_NAME}.app" \
          --app-drop-link 450 200 \
          "${dmg_path}" \
          "${app_path}" > /dev/null
    else
        echo_warn "未检测到 create-dmg，将使用基础 hdiutil 打包..."

        # 临时目录
        local dmg_temp="${BASE_BUILD_DIR}/temp_${arch}"
        rm -rf "${dmg_temp}"
        mkdir -p "${dmg_temp}"

        cp -R "${app_path}" "${dmg_temp}/"
        ln -s /Applications "${dmg_temp}/Applications"

        if [ -f "${INSTALL_MD}" ]; then
            cp "${INSTALL_MD}" "${dmg_temp}/安装说明.md"
        fi

        hdiutil create -volname "${volume_name}" \
                       -srcfolder "${dmg_temp}" \
                       -ov -format UDZO \
                       "${dmg_path}" > /dev/null

        rm -rf "${dmg_temp}"
    fi

    if [ $? -eq 0 ]; then
        echo_info "${arch} DMG 创建完成: ${dmg_name}"
    else
        echo_error "${arch} DMG 创建失败!"
        exit 1
    fi
}

show_status() {
    echo ""
    echo "============================================================"
    echo -e "${GREEN}✅ 所有架构打包完成!${NC}"
    echo "============================================================"
    echo ""
    for arch in "${ARCHS[@]}"; do
        local dmg_path="${BASE_BUILD_DIR}/${APP_NAME}_${arch}.dmg"
        local size=$(du -h "${dmg_path}" | cut -f1)
        echo "  📦 ${APP_NAME}_${arch}.dmg (${size})"
    done
    echo ""
    echo "  📍 输出目录: ${BASE_BUILD_DIR}"
    echo "  ⚠️  注意: 这些是未签名的 DMG，必须按照安装说明手动信任"
    echo "============================================================"
}

main() {
    echo ""
    echo "============================================================"
    echo "  ${APP_NAME} 多架构打包工具"
    echo "============================================================"
    echo ""

    clean_build

    for arch in "${ARCHS[@]}"; do
        build_app "$arch"
        local app_path=$(find_app_path "$arch")
        create_dmg "$arch" "$app_path"
    done

    show_status
}

main "$@"
