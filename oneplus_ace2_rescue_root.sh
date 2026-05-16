#!/usr/bin/env bash
# OnePlus Ace 2 (一加 Ace 2) fastboot rescue/flashing/root helper
#
# Scope:
#   - Helps recover devices that can still enter bootloader/fastboot or fastbootd.
#   - Flashes official firmware images extracted from an OTA/full package payload.bin.
#   - Optionally flashes a Magisk-patched boot/init_boot image for root.
#
# Not scope:
#   - EDL/9008/MSM unbrick is not automated here; it needs platform drivers and an
#     authorized/signed programmer package. Do not run random EDL tools from the web.
#
# WARNING: flashing/rooting can erase data, void warranty, break OTA, or brick a device.
# Use only on a device you own or are authorized to repair.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_NAME="$(basename "$0")"
DEVICE_MARKETING="OnePlus Ace 2 / OnePlus 11R family"
WORK_DIR="./ace2_rescue_work"
FIRMWARE=""
PAYLOAD=""
MAGISK_APK=""
PATCHED_IMAGE=""
EXTRACTOR="auto"
MODE="doctor"
SLOT_MODE="current" # current|both
ERASE_USERDATA="no"
YES="no"
DRY_RUN="no"
FORCE="no"
REBOOT_AFTER_FLASH="yes"

# Partitions commonly present in modern OnePlus/Qualcomm payloads. The script only
# flashes image files that actually exist after extraction.
BOOTLOADER_FASTBOOT_PARTS=(
  abl aop aop_config bluetooth boot cpucp devcfg dsp dtbo featenabler hyp imagefv
  init_boot keymaster modem multiimgoem multiimgqti oplus_sec oplusstanvbk qupfw
  recovery shrm splash tz uefisecapp uefi vbmeta vbmeta_system vbmeta_vendor vendor_boot xbl xbl_config xbl_ramdump
)
FASTBOOTD_PARTS=(
  system system_ext product vendor odm my_product my_engineering my_heytap my_manifest
  my_region my_stock my_version my_preload my_carrier
)

log() { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
err() { printf '\033[1;31m[ERR ]\033[0m %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }

run() {
  if [[ "$DRY_RUN" == "yes" ]]; then
    printf '[DRY-RUN]' >&2; printf ' %q' "$@" >&2; printf '\n' >&2
  else
    printf '[RUN]' >&2; printf ' %q' "$@" >&2; printf '\n' >&2
    "$@"
  fi
}

usage() {
  cat <<USAGE
$SCRIPT_NAME - 一加 Ace 2 自动刷写/救砖/Root 辅助脚本

用法:
  ./$SCRIPT_NAME --mode doctor
  ./$SCRIPT_NAME --mode flash --firmware 官方完整包.zip --yes
  ./$SCRIPT_NAME --mode flash --payload payload.bin --yes
  ./$SCRIPT_NAME --mode root-flash --patched-image magisk_patched-xxxxx.img --yes
  ./$SCRIPT_NAME --mode all --firmware 官方完整包.zip --patched-image magisk_patched.img --yes

模式:
  doctor       检查 adb/fastboot/设备连接/解锁状态/环境依赖（默认）
  extract      仅从 firmware.zip 或 payload.bin 解包镜像
  flash        刷写解包得到的官方镜像（fastboot + fastbootd）
  root-prep    从固件中导出待 Magisk 修补的 init_boot/boot 镜像，并可安装 Magisk APK
  root-flash   刷入 Magisk 已修补的 init_boot/boot 镜像实现 Root
  all          extract + flash + root-flash（需要 --patched-image）

参数:
  --firmware PATH        官方完整 OTA/线刷包 zip，里面应包含 payload.bin
  --payload PATH         直接指定 payload.bin
  --work-dir DIR         工作目录，默认: $WORK_DIR
  --magisk-apk PATH      Magisk APK；root-prep 时安装到手机（修补仍需在手机上确认）
  --patched-image PATH   Magisk 修补后的 init_boot/boot 镜像，用于 root-flash/all
  --slot current|both    刷当前槽或 A/B 双槽，默认: current
  --erase-userdata       flash 后清空 userdata（救砖常用，会删除所有数据）
  --force                跳过部分机型/状态保护检查（不建议）
  --dry-run              只打印命令，不实际执行
  -y, --yes              非交互确认危险操作
  -h, --help             显示帮助

重要提示:
  1. 请使用与你手机型号/地区/Android 大版本匹配的官方完整包，跨机型包可能变砖。
  2. bootloader 必须已解锁；本脚本不会帮你绕过锁或保修/安全限制。
  3. 如果只能进 Qualcomm 9008/EDL，本脚本无能为力，请走官方售后或可信授权工具。
USAGE
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode) MODE="${2:-}"; shift 2 ;;
      --firmware) FIRMWARE="${2:-}"; shift 2 ;;
      --payload) PAYLOAD="${2:-}"; shift 2 ;;
      --work-dir) WORK_DIR="${2:-}"; shift 2 ;;
      --magisk-apk) MAGISK_APK="${2:-}"; shift 2 ;;
      --patched-image) PATCHED_IMAGE="${2:-}"; shift 2 ;;
      --slot) SLOT_MODE="${2:-}"; shift 2 ;;
      --erase-userdata) ERASE_USERDATA="yes"; shift ;;
      --force) FORCE="yes"; shift ;;
      --dry-run) DRY_RUN="yes"; shift ;;
      -y|--yes) YES="yes"; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "未知参数: $1（用 --help 查看帮助）" ;;
    esac
  done
  case "$MODE" in doctor|extract|flash|root-prep|root-flash|all) ;; *) die "不支持的 --mode: $MODE" ;; esac
  case "$SLOT_MODE" in current|both) ;; *) die "--slot 只能是 current 或 both" ;; esac
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "缺少命令: $1"; }
maybe_cmd() { command -v "$1" >/dev/null 2>&1; }

check_host_tools() {
  need_cmd adb
  need_cmd fastboot
  need_cmd awk
  need_cmd sed
  need_cmd unzip
  need_cmd sha256sum
}

confirm_danger() {
  [[ "$YES" == "yes" ]] && return 0
  cat >&2 <<'PROMPT'
即将执行刷机/Root 相关操作，可能清空数据或导致设备无法启动。
如确认继续，请重新运行并添加 --yes。
PROMPT
  exit 2
}

ensure_work_dirs() {
  mkdir -p "$WORK_DIR" "$WORK_DIR/images" "$WORK_DIR/logs"
}

fastboot_var() {
  local key="$1"
  fastboot getvar "$key" 2>&1 | awk -F': ' -v k="$key" '$0 ~ k":" {print $2; found=1} END {if (!found) exit 0}' | tr -d '\r'
}

adb_state() { adb get-state 2>/dev/null || true; }

wait_for_fastboot() {
  log "等待 fastboot 设备..."
  run fastboot devices
}

check_device_state() {
  log "ADB 状态: $(adb_state || true)"
  log "Fastboot 设备列表:"
  fastboot devices || true

  local product unlocked current_slot secure
  product="$(fastboot_var product || true)"
  unlocked="$(fastboot_var unlocked || true)"
  current_slot="$(fastboot_var current-slot || true)"
  secure="$(fastboot_var secure || true)"

  [[ -n "$product" ]] && log "fastboot product: $product" || warn "未读到 fastboot product；如果设备未在 bootloader，请先进入 fastboot。"
  [[ -n "$current_slot" ]] && log "current-slot: $current_slot"
  [[ -n "$unlocked" ]] && log "unlocked: $unlocked"
  [[ -n "$secure" ]] && log "secure: $secure"

  if [[ -n "$unlocked" && "$unlocked" != "yes" && "$unlocked" != "unlocked" && "$FORCE" != "yes" ]]; then
    die "bootloader 看起来未解锁。请先用官方方式解锁；如确认误判可加 --force。"
  fi

  if [[ -n "$product" && "$FORCE" != "yes" ]]; then
    case "${product,,}" in
      *ace*|*11r*|*phk*|*cph2487*|*oplus*)
        log "机型标识看起来属于 $DEVICE_MARKETING 或相近机型。"
        ;;
      *)
        warn "机型标识 '$product' 未能确认是一加 Ace 2/11R。"
        die "为避免误刷，已停止；如你确认固件匹配，可加 --force。"
        ;;
    esac
  fi
}

resolve_payload() {
  ensure_work_dirs
  if [[ -n "$PAYLOAD" ]]; then
    [[ -f "$PAYLOAD" ]] || die "payload 不存在: $PAYLOAD"
    ln -sf "$(realpath "$PAYLOAD")" "$WORK_DIR/payload.bin"
  elif [[ -n "$FIRMWARE" ]]; then
    [[ -f "$FIRMWARE" ]] || die "firmware 不存在: $FIRMWARE"
    log "从固件包提取 payload.bin: $FIRMWARE"
    run unzip -p "$FIRMWARE" payload.bin > "$WORK_DIR/payload.bin"
  else
    die "该模式需要 --firmware 或 --payload"
  fi
  [[ -s "$WORK_DIR/payload.bin" ]] || die "payload.bin 为空或提取失败"
  sha256sum "$WORK_DIR/payload.bin" | tee "$WORK_DIR/logs/payload.sha256"
}

extract_payload() {
  resolve_payload
  log "开始解包 payload.bin 到 $WORK_DIR/images"

  if maybe_cmd payload-dumper-go; then
    run payload-dumper-go -o "$WORK_DIR/images" "$WORK_DIR/payload.bin"
  elif maybe_cmd payload-dumper; then
    run payload-dumper --out "$WORK_DIR/images" "$WORK_DIR/payload.bin"
  elif maybe_cmd python3 && python3 -c 'import payload_dumper' >/dev/null 2>&1; then
    run python3 -m payload_dumper --out "$WORK_DIR/images" "$WORK_DIR/payload.bin"
  else
    die "未找到 payload 解包器。请安装 payload-dumper-go 或 python payload-dumper 后重试。"
  fi

  find "$WORK_DIR/images" -maxdepth 1 -type f -name '*.img' -printf '%f\n' | sort | tee "$WORK_DIR/logs/extracted-images.txt"
  log "解包完成。"
}

image_for_part() {
  local part="$1"
  local img="$WORK_DIR/images/${part}.img"
  [[ -f "$img" ]] && printf '%s' "$img"
}

slot_suffixes() {
  local current
  if [[ "$SLOT_MODE" == "both" ]]; then
    printf '%s\n' _a _b
  else
    current="$(fastboot_var current-slot || true)"
    case "$current" in
      a|b) printf '_%s\n' "$current" ;;
      _a|_b) printf '%s\n' "$current" ;;
      *) printf '\n' ;;
    esac
  fi
}

flash_partition() {
  local part="$1" img="$2" suffix
  if [[ "$SLOT_MODE" == "both" || -n "$(fastboot_var current-slot || true)" ]]; then
    while read -r suffix; do
      [[ -n "$suffix" ]] || { run fastboot flash "$part" "$img"; continue; }
      run fastboot flash "${part}${suffix}" "$img"
    done < <(slot_suffixes)
  else
    run fastboot flash "$part" "$img"
  fi
}

flash_group() {
  local group_name="$1"; shift
  local part img
  log "刷写分组: $group_name"
  for part in "$@"; do
    img="$(image_for_part "$part" || true)"
    if [[ -n "$img" ]]; then
      flash_partition "$part" "$img"
    fi
  done
}

flash_official_images() {
  confirm_danger
  check_host_tools
  ensure_work_dirs
  [[ -d "$WORK_DIR/images" ]] || die "缺少镜像目录: $WORK_DIR/images，请先 --mode extract"

  check_device_state
  wait_for_fastboot

  flash_group "bootloader fastboot" "${BOOTLOADER_FASTBOOT_PARTS[@]}"

  log "尝试进入 fastbootd 以刷写动态分区..."
  run fastboot reboot fastboot
  sleep 5
  run fastboot devices
  flash_group "userspace fastbootd" "${FASTBOOTD_PARTS[@]}"

  if [[ "$ERASE_USERDATA" == "yes" ]]; then
    warn "按 --erase-userdata 请求清空 userdata。"
    run fastboot -w
  fi

  if [[ "$REBOOT_AFTER_FLASH" == "yes" ]]; then
    log "官方镜像刷写完成，重启设备。"
    run fastboot reboot
  else
    log "官方镜像刷写完成，按调用方要求暂不重启。"
  fi
}

choose_root_partition() {
  if [[ -f "$WORK_DIR/images/init_boot.img" ]]; then
    printf 'init_boot'
  elif [[ -f "$WORK_DIR/images/boot.img" ]]; then
    printf 'boot'
  else
    die "未找到 init_boot.img 或 boot.img；请先解包官方固件。"
  fi
}

root_prep() {
  check_host_tools
  ensure_work_dirs
  local part img out
  part="$(choose_root_partition)"
  img="$WORK_DIR/images/${part}.img"
  out="$WORK_DIR/${part}_for_magisk.img"
  cp -f "$img" "$out"
  sha256sum "$out" | tee "$WORK_DIR/logs/${part}_for_magisk.sha256"
  log "已导出待修补镜像: $out"
  log "请在手机 Magisk 中选择“安装 -> 选择并修补一个文件”，修补该镜像后把 magisk_patched*.img 传回电脑。"

  if [[ -n "$MAGISK_APK" ]]; then
    [[ -f "$MAGISK_APK" ]] || die "Magisk APK 不存在: $MAGISK_APK"
    log "安装 Magisk APK 到当前 ADB 设备。"
    run adb install -r "$MAGISK_APK"
    run adb push "$out" /sdcard/Download/
  fi
}

infer_patched_part() {
  local base
  base="$(basename "$PATCHED_IMAGE")"
  if [[ "$base" == *init_boot* ]]; then
    printf 'init_boot'
  elif [[ "$base" == *boot* ]]; then
    printf 'boot'
  elif [[ -f "$WORK_DIR/images/init_boot.img" ]]; then
    printf 'init_boot'
  else
    printf 'boot'
  fi
}

root_flash() {
  confirm_danger
  check_host_tools
  [[ -n "$PATCHED_IMAGE" ]] || die "root-flash/all 需要 --patched-image"
  [[ -f "$PATCHED_IMAGE" ]] || die "patched image 不存在: $PATCHED_IMAGE"
  local part
  part="$(infer_patched_part)"
  warn "将把 Magisk 修补镜像刷入分区: $part（槽策略: $SLOT_MODE）"
  check_device_state
  wait_for_fastboot
  flash_partition "$part" "$PATCHED_IMAGE"
  run fastboot reboot
  log "Root 镜像已刷入。首次开机后打开 Magisk 完成环境初始化。"
}

doctor() {
  log "主机环境检查"
  check_host_tools
  for cmd in payload-dumper-go payload-dumper python3; do
    if maybe_cmd "$cmd"; then log "找到: $cmd ($(command -v "$cmd"))"; else warn "未找到: $cmd"; fi
  done
  if maybe_cmd python3; then
    python3 - <<'PY' || true
try:
    import payload_dumper
    print('[INFO] 找到 python 模块: payload_dumper')
except Exception:
    print('[WARN] 未找到 python 模块: payload_dumper')
PY
  fi
  check_device_state || true
  log "doctor 完成。"
}

main() {
  parse_args "$@"
  case "$MODE" in
    doctor) doctor ;;
    extract) check_host_tools; extract_payload ;;
    flash) flash_official_images ;;
    root-prep) root_prep ;;
    root-flash) root_flash ;;
    all) REBOOT_AFTER_FLASH="no"; extract_payload; flash_official_images; run fastboot reboot bootloader; sleep 5; root_flash ;;
  esac
}

main "$@"
