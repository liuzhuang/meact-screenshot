#!/bin/bash
# 快速运行拼接算法测试
# 用法：
#   scripts/run_stitcher_test.sh              # 运行所有测试
#   scripts/run_stitcher_test.sh replay <case-dir> [artifact-dir]  # 回放明确指定的真实帧 case
#   scripts/run_stitcher_test.sh replay-diagnostic <case-dir> [artifact-dir]  # 复现没有真值的问题 case
#   scripts/run_stitcher_test.sh verbose      # 显示详细 print 输出

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE_DIR="$REPO_ROOT/StitcherKit"
INVOCATION_DIR="$PWD"

if [ ! -d "$PACKAGE_DIR" ]; then
    echo "❌ 错误：找不到 StitcherKit 目录：$PACKAGE_DIR"
    exit 1
fi

cd "$PACKAGE_DIR" || exit 1

echo "======================================"
echo "🧪 ImageStitcher 单元测试"
echo "======================================"
echo "📍 包目录: $PACKAGE_DIR"
echo ""

EXIT_CODE=0

replay_path() {
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        *) printf '%s/%s\n' "$INVOCATION_DIR" "$1" ;;
    esac
}

resolve_artifact_path() {
    local requested="$1"
    if [ -d "$requested" ]; then
        (cd "$requested" && pwd -P)
        return
    fi

    local parent name guard_parent
    parent="$(dirname "$requested")"
    name="$(basename "$requested")"
    guard_parent="$(cd "$parent" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s\n' "$guard_parent" "$name"
}

run_replay() {
    local allow_missing_expected="$1"
    local case_dir="${2:-}"
    local artifact_dir="${3:-}"

    if [ -n "$case_dir" ]; then
        case_dir="$(replay_path "$case_dir")"
    fi
    if [ -n "$artifact_dir" ]; then
        artifact_dir="$(replay_path "$artifact_dir")"
    fi

    if [ -z "$case_dir" ] || [ ! -d "$case_dir" ]; then
        echo "❌ 回放 case 目录不存在：$case_dir"
        return 2
    fi
    local case_path artifact_path
    case_path="$(cd "$case_dir" && pwd -P)"

    if [ -z "$artifact_dir" ]; then
        artifact_dir="$(mktemp -d -t meact-scroll-replay.XXXXXX)" || return 2
        artifact_path="$(cd "$artifact_dir" && pwd -P)"
    else
        artifact_path="$(resolve_artifact_path "$artifact_dir")" || {
            echo "❌ 回放产物目录的父目录不存在：$artifact_dir"
            return 2
        }
    fi

    case "$artifact_path/" in
        "$case_path/"*)
            echo "❌ 产物目录不能位于 case 目录内：$artifact_path"
            return 2
            ;;
    esac
    if ! mkdir -p "$artifact_path"; then
        echo "❌ 无法创建回放产物目录：$artifact_path"
        return 2
    fi

    echo "📦 回放产物目录: $artifact_path"
    MEACT_SCROLL_REPLAY_CASE="$case_path" \
        MEACT_SCROLL_REPLAY_ARTIFACT_DIR="$artifact_path" \
        MEACT_SCROLL_REPLAY_ALLOW_MISSING_EXPECTED="$allow_missing_expected" \
        swift test --filter RealFrameStitchTests 2>&1
}

case "${1:-}" in
    replay)
        if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
            echo "❌ 用法：scripts/run_stitcher_test.sh replay <case-dir> [artifact-dir]"
            exit 2
        fi
        echo "🎬 验证真实帧正确样本..."
        run_replay 0 "$2" "${3:-}"
        EXIT_CODE=$?
        ;;
    replay-diagnostic)
        if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
            echo "❌ 用法：scripts/run_stitcher_test.sh replay-diagnostic <case-dir> [artifact-dir]"
            exit 2
        fi
        echo "🩺 复现没有真值的问题 case..."
        run_replay 1 "$2" "${3:-}"
        EXIT_CODE=$?
        ;;
    verbose)
        swift test --verbose 2>&1
        EXIT_CODE=$?
        ;;
    *)
        # 过滤编译噪音，只显示测试结果和关键日志
        TEST_LOG="$(mktemp -t meact-stitcher-test.XXXXXX)"
        swift test >"$TEST_LOG" 2>&1
        EXIT_CODE=$?
        grep -E "(Test Suite|Test Case|error:|✅|❌|⏭|Stitcher|StitcherTest|passed|failed|PASSED|FAILED|帧|导出|加载|拼接完成|尺寸)" "$TEST_LOG"
        rm -f "$TEST_LOG"
        ;;
esac

echo ""
if [ $EXIT_CODE -eq 0 ]; then
    echo "✨ 所有测试通过！"
else
    echo "💥 有测试失败，请检查上面的输出"
fi

exit $EXIT_CODE
