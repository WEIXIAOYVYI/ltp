#!/bin/bash
# ============================================================
# LTP mm 模块静态编译脚本（musl 多架构）
#
# 使用 musl libc 交叉工具链，静态编译干净利落，
# 没有 glibc 的 pthread/NSS/whole-archive 问题。
#
# 用法：
#   ./build_mm_static.sh [target]
#   ./build_mm_static.sh -c [target]       # 跳过 configure
#   ./build_mm_static.sh -C                # 清理
#   ./build_mm_static.sh -h
#   ./build_mm_static.sh all               # 全部架构
#
# 目标架构：
#   arm64       - AArch64 [默认]
#   x86_64      - x86 64-bit
#   riscv64     - RISC-V 64-bit
#   loongarch64 - 龙芯 LoongArch 64-bit
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# ============================================================
# 架构与工具链
# ============================================================
# 编译器发现策略（优先级从高到低）：
#   1. 环境变量 MUSL_HOME  — 指向 musl 工具链安装根目录
#      例如: export MUSL_HOME=/path/to/musl-cross-make/output
#   2. PATH 查找           — 直接在 PATH 里找 <host>-gcc
#   3. 常见路径回退        — 尝试几个已知位置
#
# 设置方法（选一种）：
#   export MUSL_HOME=/data/home/lzx/下载/musl-cross-make/output
#   export PATH="$MUSL_HOME/bin:$PATH"

NATIVE_ARCH="arm64"

ARCH_TUPLES="
    arm64       aarch64-linux-musl
    x86_64      x86_64-linux-musl
    riscv64     riscv64-linux-musl
    loongarch64 loongarch64-linux-musl
"

# 从 arch 别名查 host triplet
arch_to_host() {
    local alias="$1"
    local found=""
    while read -r a t; do
        [[ -z "$a" ]] && continue
        [[ "$a" == "$alias" ]] && { found="$t"; break; }
    done <<< "$ARCH_TUPLES"
    [[ -z "$found" ]] && { echo "未知架构: $alias" >&2; return 1; }
    echo "$found"
}

# 查找 musl 交叉编译器
# 优先级: MUSL_HOME > PATH，MUSL_HOME 没有的架构继续 fallthrough 到 PATH
find_musl_gcc() {
    local host="$1"
    local gcc_name="${host}-gcc"

    # 1) MUSL_HOME (如果设置了)
    if [[ -n "${MUSL_HOME:-}" ]] && [[ -x "$MUSL_HOME/bin/$gcc_name" ]]; then
        echo "$MUSL_HOME/bin/$gcc_name"
        return 0
    fi

    # 2) PATH 查找 (MUSL_HOME 没命中或未设置时走这里)
    if cmd="$(command -v "$gcc_name" 2>/dev/null)"; then
        echo "$cmd"
        return 0
    fi

    # 3) MUSL_HOME 设了但该架构不在里面，给个明确提示
    if [[ -n "${MUSL_HOME:-}" ]]; then
        echo "find_musl_gcc: ${gcc_name} 不在 MUSL_HOME ($MUSL_HOME) 也不在 PATH 中" >&2
    fi
    return 1
}

# musl 静态链接: -static 就够了
STATIC_LDFLAGS="-static"

TARGETS="arm64 x86_64 riscv64 loongarch64"

# ============================================================
# 参数解析
# ============================================================
DO_CONFIGURE=1
DO_CLEAN=0
TARGET=""
ALL_TARGETS=0

usage() {
    echo "用法: $0 [选项] [target]"
    echo ""
    echo "目标架构 (musl libc 静态编译):"
    for a in $TARGETS; do
        local host; host=$(arch_to_host "$a")
        local gcc; gcc=$(find_musl_gcc "$host" 2>/dev/null || echo "(未找到)")
        local tag=""; [[ "$a" == "$NATIVE_ARCH" ]] && tag=" [默认]"
        printf "  %-12s -> %s%s\n" "$a" "$host" "$tag"
        printf "             编译器: %s\n" "$gcc"
    done
    echo "  all            -> 全部架构"
    echo ""
    echo "选项:"
    echo "  -c    跳过 configure"
    echo "  -C    清理所有产物"
    echo "  -h    显示此帮助"
    echo ""
    echo "环境变量:"
    echo "  MUSL_HOME     musl 工具链根目录 (默认: PATH 查找)"
    echo "  例如: export MUSL_HOME=/path/to/musl-cross-make/output"
    echo ""
    echo "工具链下载: https://musl.cc/"
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -c) DO_CONFIGURE=0; shift ;;
        -C) DO_CLEAN=1; shift ;;
        -h|--help) usage ;;
        all) ALL_TARGETS=1; shift ;;
        arm64|x86_64|riscv64|loongarch64) TARGET="$1"; shift ;;
        *)
            echo "错误: 未知参数 '$1'"
            echo "支持的架构: $TARGETS all"
            exit 1
            ;;
    esac
done

TARGET="${TARGET:-$NATIVE_ARCH}"

# ============================================================
# 清理
# ============================================================
if [[ $DO_CLEAN -eq 1 ]]; then
    echo "==> 清理..."
    if [[ -f include/mk/config.mk ]]; then
        make -C testcases/kernel/mem clean 2>/dev/null || true
    fi
    if [[ -f config.status ]] || [[ -f config.log ]]; then
        make distclean 2>/dev/null || true
    fi
    rm -rf output/
    echo "    清理完成"
    exit 0
fi

# ============================================================
# 编译单个架构
# ============================================================
build_arch() {
    local arch="$1"
    local host;  host=$(arch_to_host "$arch") || return 1
    local gcc;   gcc=$(find_musl_gcc "$host") || {
        echo ""
        echo "  ╔══════════════════════════════════════════════╗"
        echo "  ║  缺少 musl 工具链: ${host}-gcc              ║"
        echo "  ╠══════════════════════════════════════════════╣"
        echo "  ║  设置 MUSL_HOME 或将其加入 PATH:             ║"
        printf "  ║  export MUSL_HOME=/path/to/musl/output       ║\n"
        echo "  ║                                              ║"
        echo "  ║  下载: https://musl.cc/                       ║"
        echo "  ╚══════════════════════════════════════════════╝"
        return 1
    }
    local output="output/$arch"

    echo ""
    echo "══════════════════════════════════════════════════"
    echo "  目标: $arch  |  $host  |  musl libc"
    echo "══════════════════════════════════════════════════"
    echo "    编译器: $gcc"
    echo "    版本:   $($gcc --version 2>/dev/null | head -1)"

    # 清理上轮编译
    if [[ -f include/mk/config.mk ]]; then
        echo "==> 清理上轮..."
        make -C testcases/kernel/mem clean 2>/dev/null || true
        make distclean 2>/dev/null || true
    fi

    # autotools
    if [[ ! -f configure ]]; then
        echo "==> autotools..."
        make autotools 2>/dev/null
    fi

    # configure
    echo "==> configure ($arch)..."
    ./configure \
        --host="$host" \
        CC="$gcc" \
        LDFLAGS="$STATIC_LDFLAGS" \
        2>&1 | tail -3

    if ! grep -q -- '-static' include/mk/config.mk; then
        echo "错误: 未写入 config.mk"
        return 1
    fi

    # 编译
    echo "==> 编译..."
    make -C testcases/kernel/mem 2>&1 | grep -E '^(CC |LD |HOSTCC )' | tail -5

    # 收集产物
    echo "==> 收集到 $output/"
    rm -rf "$output"
    mkdir -p "$output"

    local count=0
    while IFS= read -r -d '' binary; do
        local rel="${binary#testcases/kernel/mem/}"
        local dest_dir="$output/$(dirname "$rel")"
        mkdir -p "$dest_dir"
        cp "$binary" "$dest_dir/"
        ((count++)) || true
    done < <(find testcases/kernel/mem -type f -executable \
        ! -name "*.sh" ! -name "*.py" -print0 2>/dev/null)

    # 静态验证
    local fail=0
    while IFS= read -r -d '' binary; do
        if readelf -d "$binary" 2>/dev/null | grep -q 'NEEDED'; then
            echo "    [FAIL] $binary 有动态库依赖"
            ((fail++)) || true
        fi
    done < <(find "$output" -type f -executable ! -name "*.sh" -print0 2>/dev/null)

    local sample; sample=$(find "$output" -type f -executable ! -name "*.sh" 2>/dev/null | head -1)
    local arch_label=""
    [[ -n "$sample" ]] && arch_label="$(file "$sample" | sed 's/.*: //')"

    echo ""
    printf "  %-12s | 产物: %3d | 静态: %3d | %s\n" \
        "$arch" "$count" "$((count - fail))" "$arch_label"

    if [[ $fail -gt 0 ]]; then
        echo "  ⚠ $fail 个文件有动态库依赖!"
        return 1
    fi

    return 0
}

# ============================================================
# 主流程
# ============================================================
if [[ $ALL_TARGETS -eq 1 ]]; then
    echo "╔══════════════════════════════════════════╗"
    echo "║  LTP mm 静态编译 — 全部架构 (musl)        ║"
    echo "╚══════════════════════════════════════════╝"

    FAILED=()
    for a in $TARGETS; do
        build_arch "$a" || FAILED+=("$a")
    done

    echo ""
    echo "══════════════════════════════════════════════════"
    echo "  汇总"
    echo "══════════════════════════════════════════════════"
    for a in $TARGETS; do
        local out="output/$a"
        if [[ -d "$out" ]]; then
            local c=$(find "$out" -type f -executable ! -name "*.sh" 2>/dev/null | wc -l)
            printf "  %-12s -> %s  (%d 个)\n" "$a" "$out" "$c"
        else
            printf "  %-12s -> 未产出\n" "$a"
        fi
    done

    if [[ ${#FAILED[@]} -gt 0 ]]; then
        echo ""
        echo "  失败: ${FAILED[*]}"
        exit 1
    fi
else
    build_arch "$TARGET"
fi

echo ""
echo "  完成 ✅"
