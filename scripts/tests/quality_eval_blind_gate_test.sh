#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEMP_ROOT="$(mktemp -d -t meact-quality-blind-gate.XXXXXX)"
trap 'rm -rf "$TEMP_ROOT"' EXIT

write_auto_manifest() {
    local dataset_dir="$1"
    local positive_count="$2"
    local negative_count="$3"
    local scale_key="$4"
    local scale_value="$5"
    local include_anchor="${6:-false}"

    mkdir -p "$dataset_dir"
    {
        echo '{'
        echo '  "defaultBackingScaleFactor": 1,'
        echo '  "autoRegion": ['
        local i
        for ((i = 1; i <= positive_count; i++)); do
            local scale=1
            if ((i > 10)); then
                scale=2
            fi
            if ((i == positive_count)); then
                if [[ "$scale_key" == "backingScaleFactor" ]]; then
                    scale="$scale_value"
                fi
            fi
            echo '    {'
            echo "      \"id\": \"auto-$i\","
            echo '      "split": "validation",'
            if [[ "$scale_key" == "productScale" && "$i" -eq "$positive_count" ]]; then
                echo "      \"productScale\": $scale_value,"
            elif [[ "$scale_value" == "null" && "$i" -eq "$positive_count" ]]; then
                :
            else
                echo "      \"backingScaleFactor\": $scale,"
            fi
            echo '      "category": "content-card",'
            echo '      "expectedRects": [{ "x": 0, "y": 0, "width": 10, "height": 10 }]'
            if [[ "$include_anchor" == "true" ]]; then
                echo '      ,"anchor": { "x": 5, "y": 5 }'
            fi
            if ((i < positive_count)); then
                echo '    },'
            else
                echo '    }'
            fi
        done
        echo '  ],'
        echo '  "autoRegionNegative": ['
        for ((i = 1; i <= negative_count; i++)); do
            local nscale=1
            if ((i > 3)); then
                nscale=2
            fi
            echo '    {'
            echo "      \"id\": \"negative-$i\","
            echo '      "split": "validation",'
            echo "      \"backingScaleFactor\": $nscale,"
            echo '      "category": "negative",'
            echo '      "expectedRects": []'
            if ((i < negative_count)); then
                echo '    },'
            else
                echo '    }'
            fi
        done
        echo '  ],'
        echo '  "mainDisplayAutoRegion": [],'
        echo '  "scrollCapture": [],'
        echo '  "mainDisplayScrollCapture": []'
        echo '}'
    } >"$dataset_dir/manifest.json"
}

expect_auto_rejection() {
    local name="$1"
    local expected_message="$2"
    local positive_count="$3"
    local negative_count="$4"
    local scale_key="$5"
    local scale_value="$6"
    local include_anchor="${7:-false}"
    local dataset_dir="$TEMP_ROOT/$name-dataset"
    local artifact_dir="$TEMP_ROOT/$name-artifacts"
    local output_log="$TEMP_ROOT/$name-output.log"

    write_auto_manifest \
        "$dataset_dir" \
        "$positive_count" \
        "$negative_count" \
        "$scale_key" \
        "$scale_value" \
        "$include_anchor"

    if swift run --package-path "$REPO_ROOT/StitcherKit" quality-eval \
        auto-region \
        "$dataset_dir" validation "$artifact_dir" --blind \
        >"$output_log" 2>&1; then
        echo "❌ $name 被错误放行"
        exit 1
    fi

    if ! grep -q "$expected_message" "$output_log"; then
        echo "❌ $name 返回了非预期错误"
        cat "$output_log"
        exit 1
    fi
    test ! -e "$artifact_dir/summary.json"
    test ! -e "$artifact_dir/case-results.json"
}

expect_auto_rejection \
    "too-few-positives" \
    "自动拾取盲测至少需要正例 15 组、负例 6 组" \
    14 6 \
    "backingScaleFactor" 2

expect_auto_rejection \
    "too-few-negatives" \
    "自动拾取盲测至少需要正例 15 组、负例 6 组" \
    15 5 \
    "backingScaleFactor" 2

expect_auto_rejection \
    "legacy-product-scale" \
    "生产盲测不接受旧 productScale" \
    15 6 \
    "productScale" 2

expect_auto_rejection \
    "missing-native-scale" \
    "生产盲测每个样本都必须显式记录 backingScaleFactor" \
    15 6 \
    "backingScaleFactor" null

expect_auto_rejection \
    "unsupported-native-scale" \
    "生产盲测只接受 1x 和 2x 目标屏幕原生倍率样本" \
    15 6 \
    "backingScaleFactor" 3

expect_auto_rejection \
    "forbidden-anchor" \
    "自动拾取标签不得包含 anchor" \
    15 6 \
    "backingScaleFactor" 2 \
    true

mkdir -p "$TEMP_ROOT/used-artifacts"
touch "$TEMP_ROOT/used-artifacts/summary.json"
write_auto_manifest \
    "$TEMP_ROOT/reused-dataset" \
    15 6 \
    "backingScaleFactor" 2
if swift run --package-path "$REPO_ROOT/StitcherKit" quality-eval \
    auto-region \
    "$TEMP_ROOT/reused-dataset" validation "$TEMP_ROOT/used-artifacts" --blind \
    >"$TEMP_ROOT/reused-output.log" 2>&1; then
    echo "❌ 非空盲测产物目录被错误复用"
    exit 1
fi
grep -q "盲测必须使用不存在或为空的全新产物目录" "$TEMP_ROOT/reused-output.log"

write_auto_manifest \
    "$TEMP_ROOT/duplicate-positive-dataset" \
    15 6 \
    "backingScaleFactor" 2
for i in $(seq 1 15); do
    scale_dir="1x"
    if ((i > 10)); then
        scale_dir="2x"
    fi
    mkdir -p "$TEMP_ROOT/duplicate-positive-dataset/validation/main-display/$scale_dir/auto-region/auto-$i"
    printf '%s' "auto-$i" >"$TEMP_ROOT/duplicate-positive-dataset/validation/main-display/$scale_dir/auto-region/auto-$i/source.png"
done
for i in $(seq 1 6); do
    mkdir -p "$TEMP_ROOT/duplicate-positive-dataset/validation/main-display/1x/auto-region/negative-$i"
    printf '%s' "negative-$i" >"$TEMP_ROOT/duplicate-positive-dataset/validation/main-display/1x/auto-region/negative-$i/source.png"
done
printf 'same-source' >"$TEMP_ROOT/duplicate-positive-dataset/validation/main-display/1x/auto-region/auto-1/source.png"
printf 'same-source' >"$TEMP_ROOT/duplicate-positive-dataset/validation/main-display/1x/auto-region/auto-2/source.png"
if swift run --package-path "$REPO_ROOT/StitcherKit" quality-eval \
    auto-region \
    "$TEMP_ROOT/duplicate-positive-dataset" validation "$TEMP_ROOT/duplicate-positive-artifacts" --blind \
    >"$TEMP_ROOT/duplicate-positive-output.log" 2>&1; then
    echo "❌ 复用同一图片的自动拾取正例被错误放行"
    exit 1
fi
grep -q "自动拾取正例不能复用同一 source.png" "$TEMP_ROOT/duplicate-positive-output.log"
test ! -e "$TEMP_ROOT/duplicate-positive-artifacts/summary.json"

write_auto_manifest \
    "$TEMP_ROOT/invalid-positive-image-dataset" \
    15 6 \
    "backingScaleFactor" 2
for i in $(seq 1 15); do
    scale_dir="1x"
    if ((i > 10)); then
        scale_dir="2x"
    fi
    mkdir -p "$TEMP_ROOT/invalid-positive-image-dataset/validation/main-display/$scale_dir/auto-region/auto-$i"
    printf '%s' "auto-$i" >"$TEMP_ROOT/invalid-positive-image-dataset/validation/main-display/$scale_dir/auto-region/auto-$i/source.png"
done
for i in $(seq 1 6); do
    mkdir -p "$TEMP_ROOT/invalid-positive-image-dataset/validation/main-display/1x/auto-region/negative-$i"
    printf '%s' "negative-$i" >"$TEMP_ROOT/invalid-positive-image-dataset/validation/main-display/1x/auto-region/negative-$i/source.png"
done
if swift run --package-path "$REPO_ROOT/StitcherKit" quality-eval \
    auto-region \
    "$TEMP_ROOT/invalid-positive-image-dataset" validation "$TEMP_ROOT/invalid-positive-image-artifacts" --blind \
    >"$TEMP_ROOT/invalid-positive-image-output.log" 2>&1; then
    echo "❌ 损坏的自动拾取正例图片被错误放行"
    exit 1
fi
grep -q "自动拾取正例 source.png 不是有效图片" "$TEMP_ROOT/invalid-positive-image-output.log"
test ! -e "$TEMP_ROOT/invalid-positive-image-artifacts/summary.json"

# scroll-offset still rejects missing physicalOffsets / scale quotas
write_scroll_manifest() {
    local dataset_dir="$1"
    mkdir -p "$dataset_dir"
    cat >"$dataset_dir/manifest.json" <<JSON
{
  "defaultBackingScaleFactor": 1,
  "autoRegion": [],
  "autoRegionNegative": [],
  "mainDisplayAutoRegion": [],
  "scrollCapture": [
    {
      "id": "scroll-one",
      "split": "validation",
      "backingScaleFactor": 1,
      "frameSize": { "width": 10, "height": 10 },
      "truthSize": { "width": 10, "height": 20 },
      "frameOffsets": [0, 10],
      "physicalOffsets": [0, 10]
    },
    {
      "id": "scroll-two",
      "split": "validation",
      "backingScaleFactor": 1,
      "frameSize": { "width": 10, "height": 10 },
      "truthSize": { "width": 10, "height": 20 },
      "frameOffsets": [0, 10],
      "physicalOffsets": [0, 10]
    },
    {
      "id": "scroll-three",
      "split": "validation",
      "backingScaleFactor": 2,
      "frameSize": { "width": 10, "height": 10 },
      "truthSize": { "width": 10, "height": 20 },
      "frameOffsets": [0, 10],
      "physicalOffsets": [0, 10]
    },
    {
      "id": "scroll-four",
      "split": "validation",
      "backingScaleFactor": 1,
      "frameSize": { "width": 10, "height": 10 },
      "truthSize": { "width": 10, "height": 20 },
      "frameOffsets": [0, 10],
      "physicalOffsets": [0, 10]
    }
  ],
  "mainDisplayScrollCapture": []
}
JSON
}

write_scroll_manifest "$TEMP_ROOT/missing-scroll-2x-dataset"
if swift run --package-path "$REPO_ROOT/StitcherKit" quality-eval \
    scroll-offset \
    "$TEMP_ROOT/missing-scroll-2x-dataset" validation "$TEMP_ROOT/missing-scroll-2x-artifacts" --blind \
    >"$TEMP_ROOT/missing-scroll-2x-output.log" 2>&1; then
    echo "❌ 缺少第二个 2x 长截屏盲测被错误放行"
    exit 1
fi
grep -q "长截屏必须覆盖 2 个 1x、2 个 2x" "$TEMP_ROOT/missing-scroll-2x-output.log"

echo "✅ 自动拾取独立盲测契约与滚动位移配额门禁有效"
