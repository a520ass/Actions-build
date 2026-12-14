#!/bin/bash
#
# diy.sh —— 打补丁 / 装 defconfig / 跑钩子的统一入口
#
# 用法（必须在内核源码根目录执行）：
#     ../patch/linux/diy.sh <补丁目录名>
# 例：cd linux && ../patch/linux/diy.sh msm8937-6.19
#
# 依次完成三件事，任何一步缺少对应文件都会自动跳过，不会报错：
#   1. 打补丁      patch/<名称>/*.patch   —— 没有就跳过
#   2. 装 defconfig patch/<名称>/defconfig -> arch/$ARCH/configs/diy_defconfig —— 没有就跳过
#   3. 跑钩子      patch/<名称>/*.sh      —— 没有就跳过
#
# 可调环境变量：
#   ARCH              目标架构，默认按源码树自动判断（存在 arch/arm64 视为 arm64）
#   DIY_DEFCONFIG     指定补丁目录里哪个文件当 defconfig，默认先找 defconfig，再取最新的 *defconfig*
#   DIY_PATCH_STRICT  设为 1 时，任一补丁失败即让脚本非 0 退出（默认只记录不中断）
#

echo "==== diy.sh 钩子加载器 ===="

SCRIPT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
PATCH_VER="${1:?需要传入版本目录名，例如 msm8916-7.3}"
KERNEL_ROOT="$(pwd)"
PATCH_DIR="${SCRIPT_ROOT}/${PATCH_VER}"

# ARCH 兜底，工作流里 export 过就直接用
if [ -z "${ARCH:-}" ]; then
    if [ -d "${KERNEL_ROOT}/arch/arm64" ]; then
        ARCH="arm64"
    else
        ARCH="arm"
    fi
fi
export ARCH

echo "PATCH_VER: ${PATCH_VER}"
echo "PATCH_DIR: ${PATCH_DIR}"
echo "KERNEL_ROOT: ${KERNEL_ROOT}"
echo "ARCH: ${ARCH}"
echo "=========================="

cd "${KERNEL_ROOT}" || exit 1

if [ ! -d "${PATCH_DIR}" ]; then
    echo "补丁目录不存在，跳过打补丁/defconfig/钩子: ${PATCH_DIR}"
    exit 0
fi

# ---------- 1. 打补丁 ----------
patch_ok=0
patch_fail=0
patch_list="$(find "${PATCH_DIR}" -maxdepth 1 -type f -name "*.patch" | LC_ALL=C sort)"

if [ -z "${patch_list}" ]; then
    echo "补丁目录内没有 *.patch，跳过打补丁"
else
    while IFS= read -r p; do
        [ -n "${p}" ] || continue
        # 删除补丁将要新建的文件，避免 patch 冲突
        if command -v lsdiff >/dev/null 2>&1; then
            lsdiff -s --strip=1 "${p}" | grep '^+' | awk '{print $2}' | while read -r f; do
                [ -n "${f}" ] && rm -f "${f}"
            done
        fi
        echo "Processing file ${p}"
        if patch --batch --silent -p1 -N < "${p}"; then
            echo "<== [S] patch file ${p}"
            patch_ok=$((patch_ok + 1))
        else
            echo "<== [F] patch file ${p}"
            patch_fail=$((patch_fail + 1))
        fi
    done <<< "${patch_list}"
fi

echo "补丁结果: 成功 ${patch_ok} 个, 失败 ${patch_fail} 个"
if [ "${patch_fail}" -gt 0 ] && [ "${DIY_PATCH_STRICT:-0}" = "1" ]; then
    echo "DIY_PATCH_STRICT=1，因补丁失败退出"
    exit 1
fi

# ---------- 2. 安装 defconfig ----------
defconfig_src=""
if [ -n "${DIY_DEFCONFIG:-}" ]; then
    if [ -f "${PATCH_DIR}/${DIY_DEFCONFIG}" ]; then
        defconfig_src="${PATCH_DIR}/${DIY_DEFCONFIG}"
    else
        echo "警告: DIY_DEFCONFIG 指定的文件不存在: ${PATCH_DIR}/${DIY_DEFCONFIG}"
    fi
fi

if [ -z "${defconfig_src}" ] && [ -f "${PATCH_DIR}/defconfig" ]; then
    defconfig_src="${PATCH_DIR}/defconfig"
fi

if [ -z "${defconfig_src}" ]; then
    cands="$(find "${PATCH_DIR}" -maxdepth 1 -type f -name "*defconfig*" | LC_ALL=C sort)"
    if [ -n "${cands}" ]; then
        defconfig_src="$(printf '%s\n' "${cands}" | tail -n 1)"
        echo "提示: 目录里没有名为 defconfig 的文件，按文件名排序取最后一个"
        echo "      候选:"
        printf '%s\n' "${cands}" | sed 's/^/        - /'
        echo "      实际使用: ${defconfig_src}"
    fi
fi

dst_cfg="${KERNEL_ROOT}/arch/${ARCH}/configs/diy_defconfig"
if [ -n "${defconfig_src}" ]; then
    mkdir -p "$(dirname "${dst_cfg}")"
    cp -f "${defconfig_src}" "${dst_cfg}"
    echo "<== [S] defconfig: ${defconfig_src} -> ${dst_cfg}"
else
    echo "补丁目录内没有 defconfig，跳过拷贝（源码树若自带 .config 或 diy_defconfig 会沿用它）"
fi

# ---------- 3. 执行版本目录内的自定义钩子 ----------
hook_list="$(find "${PATCH_DIR}" -maxdepth 1 -type f -name "*.sh" | LC_ALL=C sort)"

if [ -z "${hook_list}" ]; then
    echo "补丁目录内没有 *.sh 钩子，跳过"
else
    while IFS= read -r shshell; do
        [ -n "${shshell}" ] || continue
        echo -e "------ 执行钩子: ${shshell} ------"
        chmod +x "${shshell}"
        "${shshell}" "${PATCH_VER}" "${KERNEL_ROOT}"
        ret=$?
        if [ ${ret} -eq 0 ]; then
            echo "<== [S] shshell file ${shshell}"
        else
            echo "<== [F] shshell file ${shshell}, ret=${ret}"
        fi
    done <<< "${hook_list}"
fi

echo "钩子执行结束"
