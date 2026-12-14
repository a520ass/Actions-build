#!/bin/bash
#
# diy.sh —— Armbian 侧的补丁投放 / dt 附件 / 钩子统一入口（与 patch/diy.sh 同一套写法）
#
# 用法（必须在 armbian/build 目录执行）：
#     ../patch/armbian/diy.sh <补丁目录名> [patch_mode] [armbian_branch]
# 例：cd build && ../patch/armbian/diy.sh meson64-6.18 archive current
#
# 说明：armbian 的 compile.sh 会自己套用 patch/kernel/archive/<目录> 或
#       userpatches/kernel/<家族>-<分支> 里的 *.patch，这里只负责"把文件放到该去的地方"，
#       不再手动 patch，避免和 armbian 重复打补丁。
#
# 依次完成三件事，任何一步缺少对应文件都会自动跳过，不会报错：
#   1. 投放补丁  patch/armbian/<名称>/*.patch -> 目标补丁目录   —— 没有就跳过
#   2. 投放 dts   patch/armbian/<名称>/dts/*.dts -> 目标目录/dt  —— 没有就跳过
#   3. 执行钩子   patch/armbian/<名称>/*.sh                     —— 没有就跳过
#
# 可调环境变量：
#   PATCH_MODE          userpatches / archive，默认 archive
#                       （userpatches 用于 v23 系列的 meson64-<分支> 路径，archive 用于 v25/v26）
#   ARMBIAN_BRANCH      current / edge / legacy 等，userpatches 模式下拼目标路径用，默认 current
#   DIY_DTS_DIR         补丁目录里放 dts 的子目录名，默认 dts；设为 off 可关闭 dts 投放
#   DIY_DTS_TARGET      目标 dt 目录名，默认 dt
#   DIY_HOOK_STRICT     设为 1 时，任一钩子失败即让脚本非 0 退出（默认只记录不中断）
#

echo "==== armbian diy.sh 钩子加载器 ===="

SCRIPT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
PATCH_VER="${1:?需要传入版本目录名，例如 meson64-6.18}"
PATCH_DIR="${SCRIPT_ROOT}/${PATCH_VER}"

# 允许命令行覆盖环境变量：参数 2 = patch_mode，参数 3 = armbian_branch
PATCH_MODE="${2:-${PATCH_MODE:-archive}}"
ARMBIAN_BRANCH="${3:-${ARMBIAN_BRANCH:-current}}"
BUILD_ROOT="$(pwd)"

echo "PATCH_VER: ${PATCH_VER}"
echo "PATCH_DIR: ${PATCH_DIR}"
echo "BUILD_ROOT: ${BUILD_ROOT}"
echo "PATCH_MODE: ${PATCH_MODE}"
echo "ARMBIAN_BRANCH: ${ARMBIAN_BRANCH}"
echo "================================"

if [ ! -d "${BUILD_ROOT}/lib/functions" ]; then
    echo "错误: 当前目录不像 armbian/build（找不到 lib/functions），请在 build 目录下执行"
    exit 1
fi

if [ ! -d "${PATCH_DIR}" ]; then
    echo "补丁目录不存在，跳过投放补丁/dts/钩子: ${PATCH_DIR}"
    exit 0
fi

# 目标补丁目录：v23 走 userpatches，v25/v26 走官方 archive
if [ "${PATCH_MODE}" = "userpatches" ]; then
    DST_DIR="${BUILD_ROOT}/userpatches/kernel/meson64-${ARMBIAN_BRANCH}"
else
    DST_DIR="${BUILD_ROOT}/patch/kernel/archive/${PATCH_VER}"
fi

# ---------- 1. 投放 *.patch ----------
patch_list="$(find "${PATCH_DIR}" -maxdepth 1 -type f -name "*.patch" | LC_ALL=C sort)"
patch_ok=0
patch_skip=0

if [ -z "${patch_list}" ]; then
    echo "补丁目录内没有 *.patch，跳过投放补丁"
else
    mkdir -p "${DST_DIR}"
    while IFS= read -r p; do
        [ -n "${p}" ] || continue
        dst="${DST_DIR}/$(basename "${p}")"
        # 内容一致就不重复覆盖，日志干净些
        if [ -f "${dst}" ] && cmp -s "${p}" "${dst}"; then
            echo "<== [S] patch 已就位 ${dst}"
            patch_skip=$((patch_skip + 1))
            continue
        fi
        if cp -f "${p}" "${dst}"; then
            echo "<== [S] patch 投放 $(basename "${p}")"
            patch_ok=$((patch_ok + 1))
        else
            echo "<== [F] patch 投放 $(basename "${p}")"
            exit 1
        fi
    done <<< "${patch_list}"
    echo "补丁投放结果: 新投放 ${patch_ok} 个, 已存在 ${patch_skip} 个, 目标目录 ${DST_DIR}"
    echo "（*.patch 由 armbian compile.sh 自己套用，这里不手动 patch）"
fi

# ---------- 2. 投放 dts 附件 ----------
DTS_SRC_DIR="${PATCH_DIR}/${DIY_DTS_DIR:-dts}"
DTS_DST_DIR="${DST_DIR}/${DIY_DTS_TARGET:-dt}"

if [ "${DIY_DTS_DIR:-dts}" = "off" ]; then
    echo "DIY_DTS_DIR=off，跳过 dts 投放"
elif [ ! -d "${DTS_SRC_DIR}" ]; then
    echo "补丁目录内没有 dts 子目录，跳过 dts 投放"
else
    dts_list="$(find "${DTS_SRC_DIR}" -maxdepth 1 -type f -name "*.dts" | LC_ALL=C sort)"
    if [ -z "${dts_list}" ]; then
        echo "dts 目录内没有 *.dts，跳过 dts 投放"
    else
        mkdir -p "${DTS_DST_DIR}"
        while IFS= read -r d; do
            [ -n "${d}" ] || continue
            cp -f "${d}" "${DTS_DST_DIR}/" && echo "<== [S] dts $(basename "${d}") -> ${DTS_DST_DIR}" \
                                           || echo "<== [F] dts $(basename "${d}")"
        done <<< "${dts_list}"
    fi
fi

# ---------- 3. 执行版本目录内的自定义钩子 ----------
hook_list="$(find "${PATCH_DIR}" -maxdepth 1 -type f -name "*.sh" | LC_ALL=C sort)"
hook_ok=0
hook_fail=0

if [ -z "${hook_list}" ]; then
    echo "补丁目录内没有 *.sh 钩子，跳过"
else
    while IFS= read -r shshell; do
        [ -n "${shshell}" ] || continue
        echo "------ 执行钩子: ${shshell} ------"
        chmod +x "${shshell}"
        "${shshell}" "${PATCH_VER}" "${BUILD_ROOT}"
        ret=$?
        if [ ${ret} -eq 0 ]; then
            echo "<== [S] shshell file ${shshell}"
            hook_ok=$((hook_ok + 1))
        else
            echo "<== [F] shshell file ${shshell}, ret=${ret}"
            hook_fail=$((hook_fail + 1))
        fi
    done <<< "${hook_list}"
fi

echo "钩子结果: 成功 ${hook_ok} 个, 失败 ${hook_fail} 个"
if [ "${hook_fail}" -gt 0 ] && [ "${DIY_HOOK_STRICT:-0}" = "1" ]; then
    echo "DIY_HOOK_STRICT=1，因钩子失败退出"
    exit 1
fi

echo "diy.sh 执行结束"
