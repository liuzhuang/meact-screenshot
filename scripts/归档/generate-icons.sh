#!/bin/bash
# ============================================================
# macOS 图标生成脚本
# 从 SVG 生成 AppIcon.appiconset
# ============================================================

set -e

INPUT_SVG="../logo.svg"
OUTPUT_DIR="ScreenshotApp/ScreenshotApp/Assets.xcassets/AppIcon.appiconset"

if [ ! -f "$INPUT_SVG" ]; then
    echo "错误: 找不到输入文件 $INPUT_SVG"
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

echo "正在从 $INPUT_SVG 生成图标..."

# 定义尺寸函数
generate_icon() {
    local size=$1
    local scale=$2
    local total_size=$(($size * $scale))
    local filename="icon_${size}x${size}@${scale}x.png"

    rsvg-convert -w "$total_size" -h "$total_size" "$INPUT_SVG" -o "$OUTPUT_DIR/$filename"
    echo "  生成: $filename (${total_size}x${total_size})"
}

# 生成 macOS 规范的所有尺寸
generate_icon 16 1
generate_icon 16 2
generate_icon 32 1
generate_icon 32 2
generate_icon 128 1
generate_icon 128 2
generate_icon 256 1
generate_icon 256 2
generate_icon 512 1
generate_icon 512 2

echo "图标已生成到 $OUTPUT_DIR"
