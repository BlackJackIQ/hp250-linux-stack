#!/usr/bin/env bash
# HP 250 G6 (2XZ15ES, Board 832E, Pentium N4200 / Goldmont) Bespoke Kernel Builder
# Package: linux-hp250g6-2xz15es (cross-built in RAM on UX581GV, deployed over SSH)
# Modes:
#   ./build-hp250g6-kernel.sh                              -> combat build (-march=goldmont, ThinLTO, BORE, BBRv3)
#   ./build-hp250g6-kernel.sh --pass2a                     -> instrumented AutoFDO + dbg build
#   ./build-hp250g6-kernel.sh --autofdo <afdo> [--prep-propeller]
#   ./build-hp250g6-kernel.sh --propeller <afdo> <prop_dir>
# Extra flags:
#   --config-only  -> prepare tree, verify .config (0 mismatches), no build
#   --rust         -> enable CONFIG_RUST=y with -Ctarget-cpu=goldmont
#   --no-rust      -> disable CONFIG_RUST=y (default for lean initial combat build)
#   --no-pull      -> do not git pull upstream CachyOS PKGBUILD repo (default)
#   --pull         -> git pull upstream CachyOS PKGBUILD repo first
set -euo pipefail
unset LD_PRELOAD

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPSTREAM_ROOT="${UX581_KERNEL_SRC:-$HOME/src/linux-ux581}"
BRANCH="linux-cachyos"
KDIR="$SCRIPT_DIR/build-tree"
MODDB="$SCRIPT_DIR/hp250g6-modprobed.db"
KNOWN_OK="$SCRIPT_DIR/hp250g6-config-known-ok.txt"
PROF_DIR="$SCRIPT_DIR/profiles"
mkdir -p "$KDIR" "$PROF_DIR"

MODE="standard"
AUTOFDO_FILE=""
PROP_DIR=""
PREP_PROPELLER="no"
SYNC_UPSTREAM="no"
CONFIG_ONLY="no"
ENABLE_RUST="no"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pass2a) MODE="pass2a"; shift ;;
    --autofdo) [[ $# -ge 2 ]] || { echo "--autofdo requires a profile path" >&2; exit 2; }; MODE="autofdo"; AUTOFDO_FILE="$2"; shift 2 ;;
    --prep-propeller) PREP_PROPELLER="yes"; shift ;;
    --propeller) [[ $# -ge 3 ]] || { echo "--propeller requires <afdo> <prop_dir>" >&2; exit 2; }; MODE="propeller"; AUTOFDO_FILE="$2"; PROP_DIR="$3"; shift 3 ;;
    --no-pull) SYNC_UPSTREAM="no"; shift ;;
    --pull) SYNC_UPSTREAM="yes"; shift ;;
    --config-only) CONFIG_ONLY="yes"; shift ;;
    --rust) ENABLE_RUST="yes"; shift ;;
    --no-rust) ENABLE_RUST="no"; shift ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

[[ -f "$MODDB" ]] || { echo "ERROR: missing module DB: $MODDB" >&2; exit 1; }
[[ -d "$UPSTREAM_ROOT/$BRANCH" ]] || { echo "ERROR: missing CachyOS PKGBUILD dir: $UPSTREAM_ROOT/$BRANCH" >&2; exit 1; }

if [[ "$ENABLE_RUST" == "yes" ]]; then
  export RUSTUP_TOOLCHAIN="nightly"
fi

if [[ "$SYNC_UPSTREAM" == "yes" ]]; then
  echo "=== Syncing CachyOS/linux-cachyos upstream ==="
  git -C "$UPSTREAM_ROOT" pull --ff-only
fi

cp -f "$UPSTREAM_ROOT/$BRANCH/PKGBUILD" "$UPSTREAM_ROOT/$BRANCH/config" "$KDIR/"

# Reuse cached CachyOS kernel tarball from UX581GV workspace if present (saves bandwidth & NVMe writes).
CUR_SRCNAME="$(bash -c 'source "$1/PKGBUILD" 2>/dev/null; echo "${_srcname:-}"' _ "$KDIR")"
if [[ -n "$CUR_SRCNAME" && -f "$UPSTREAM_ROOT/ux581-kernel/${CUR_SRCNAME}.tar.gz" ]]; then
  ln -sf "$UPSTREAM_ROOT/ux581-kernel/${CUR_SRCNAME}.tar.gz" "$KDIR/${CUR_SRCNAME}.tar.gz"
  if [[ -f "$UPSTREAM_ROOT/ux581-kernel/${CUR_SRCNAME}.tar.gz.asc" ]]; then
    ln -sf "$UPSTREAM_ROOT/ux581-kernel/${CUR_SRCNAME}.tar.gz.asc" "$KDIR/${CUR_SRCNAME}.tar.gz.asc"
  fi
fi

AUTOFDO_ON="no"
AUTOFDO_NAME=""
PROPELLER_ON="no"
PROPELLER_PROFILES="no"
BUILD_DBG="no"

case "$MODE" in
  pass2a)
    AUTOFDO_ON="yes"
    BUILD_DBG="yes"
    ;;
  autofdo)
    [[ -f "$AUTOFDO_FILE" ]] || { echo "AutoFDO profile missing: $AUTOFDO_FILE" >&2; exit 1; }
    cp -f "$AUTOFDO_FILE" "$KDIR/hp250g6.afdo"
    AUTOFDO_ON="yes"
    AUTOFDO_NAME="hp250g6.afdo"
    if [[ "$PREP_PROPELLER" == "yes" ]]; then
      PROPELLER_ON="yes"
      BUILD_DBG="yes"
    fi
    ;;
  propeller)
    [[ -f "$AUTOFDO_FILE" ]] || { echo "AutoFDO profile missing: $AUTOFDO_FILE" >&2; exit 1; }
    [[ -f "$PROP_DIR/propeller_cc_profile.txt" && -f "$PROP_DIR/propeller_ld_profile.txt" ]] || {
      echo "Propeller profiles missing in $PROP_DIR" >&2; exit 1;
    }
    cp -f "$AUTOFDO_FILE" "$KDIR/hp250g6.afdo"
    cp -f "$PROP_DIR/propeller_cc_profile.txt" "$PROP_DIR/propeller_ld_profile.txt" "$KDIR/"
    AUTOFDO_ON="yes"
    AUTOFDO_NAME="hp250g6.afdo"
    PROPELLER_ON="yes"
    PROPELLER_PROFILES="yes"
    BUILD_DBG="no"
    ;;
esac

python3 - "$KDIR/PKGBUILD" "$MODDB" "$AUTOFDO_ON" "$AUTOFDO_NAME" "$PROPELLER_ON" "$PROPELLER_PROFILES" "$BUILD_DBG" "$ENABLE_RUST" <<'PY'
import pathlib, re as _re, sys

p = pathlib.Path(sys.argv[1])
moddb, afdo_on, afdo_name, prop_on, prop_prof, build_dbg, enable_rust = sys.argv[2:9]
s = p.read_text()

repls = [
    (': "${_cpusched:=cachyos}"', ': "${_cpusched:=bore}"'),
    (': "${_HZ_ticks:=1000}"', ': "${_HZ_ticks:=300}"'),
    (': "${_tickrate:=full}"', ': "${_tickrate:=idle}"'),
    (': "${_localmodcfg:=no}"', ': "${_localmodcfg:=yes}"'),
    (': "${_localmodcfg_path:="$XDG_DATA_HOME/modprobed-db/modprobed.db"}"', f': "${{_localmodcfg_path:="{moddb}"}}"'),
    (': "${_tcp_bbr3:=no}"', ': "${_tcp_bbr3:=yes}"'),
    (': "${_processor_opt:=}"', ': "${_processor_opt:=generic_v2}"'),
    (': "${_use_llvm_lto:=thin}"', ': "${_use_llvm_lto:=thin}"'),
    (': "${_build_nvidia_open:=no}"', ': "${_build_nvidia_open:=no}"'),
    (': "${_build_debug:=no}"', f': "${{_build_debug:={build_dbg}}}"'),
    (': "${_autofdo:=no}"', f': "${{_autofdo:={afdo_on}}}"'),
    (': "${_autofdo_profile_name:=}"', f': "${{_autofdo_profile_name:={afdo_name}}}"'),
    (': "${_propeller:=no}"', f': "${{_propeller:={prop_on}}}"'),
    (': "${_propeller_profiles:=no}"', f': "${{_propeller_profiles:={prop_prof}}}"'),
    ('export KBUILD_BUILD_HOST=cachyos', 'export KBUILD_BUILD_HOST=hp250g6'),
    ('make "${BUILD_FLAGS[@]}" LSMOD="${_localmodcfg_path}" localmodconfig',
     'yes "" | make "${BUILD_FLAGS[@]}" LSMOD="${_localmodcfg_path}" localmodconfig >/dev/null'),
    ('make "${BUILD_FLAGS[@]}" prepare\n    yes "" | make "${BUILD_FLAGS[@]}" config >/dev/null',
     'make "${BUILD_FLAGS[@]}" olddefconfig >/dev/null\n    make "${BUILD_FLAGS[@]}" prepare'),
    ('make -C tools/bpf/bpftool vmlinux.h feature-clang-bpf-co-re=1',
     'grep -q "^CONFIG_DEBUG_INFO_BTF=y" .config && make -C tools/bpf/bpftool vmlinux.h feature-clang-bpf-co-re=1 || true'),
    ("depends+=(clang llvm lld 'pahole>=1:1.32-2')",
     "depends+=(clang llvm lld)"),
]

def _sub1(src, pat, repl, desc):
    out, n = _re.subn(pat, repl, src, count=1, flags=_re.M)
    assert n == 1, f"Missing/ambiguous PKGBUILD target ({desc}): {pat}"
    return out

for old, new in repls:
    if old in s:
        s = s.replace(old, new, 1)
    elif ': "${_' in old and ':=' in old:
        var = old.split(':=')[0].split('${')[-1]
        val = new.split(':=')[-1].rstrip('}"')
        s = _sub1(s, rf'^: "\$\{{{_re.escape(var)}:=[^}}]*\}}"', f': "${{{var}:={val}}}"', var)
    else:
        raise AssertionError(f"Missing target: {old}")

# Handle optional BTF vmlinux.h install
if 'install -Dt "$builddir" -m644 tools/bpf/bpftool/vmlinux.h' in s:
    s = s.replace(
        'install -Dt "$builddir" -m644 tools/bpf/bpftool/vmlinux.h',
        '[ -f tools/bpf/bpftool/vmlinux.h ] && install -Dt "$builddir" -m644 tools/bpf/bpftool/vmlinux.h || true',
        1,
    )
elif 'localversion.* version vmlinux tools/bpf/bpftool/vmlinux.h' in s:
    s = s.replace(
        'localversion.* version vmlinux tools/bpf/bpftool/vmlinux.h',
        'localversion.* version vmlinux\n    [ -f tools/bpf/bpftool/vmlinux.h ] && install -Dt "$builddir" -m644 tools/bpf/bpftool/vmlinux.h || true',
        1,
    )
else:
    raise AssertionError("Missing target: vmlinux.h install in _package-headers()")

s = _sub1(
    s,
    r'^if _is_lto_kernel && \[ "\$_use_lto_suffix" = "yes"\s*\]; then[\s\S]*?^fi',
    '_pkgsuffix=hp250g6-2xz15es',
    '_pkgsuffix block',
)
s = _sub1(
    s,
    r"^pkgdesc='[^']*'",
    'pkgdesc="HP 250 G6 (2XZ15ES / Board 832E) Bespoke Kernel ${_major}.${_minor} (BORE + Clang ThinLTO + Goldmont + O3 + BBRv3)"',
    'pkgdesc',
)
s, _ = _re.subn(r'^\s*provides\+=\(linux-cachyos[^\n]*\)\n', '', s, flags=_re.M)
s, _ = _re.subn(r'^\s*replaces=\(linux-cachyos[^\n]*\)\n', '', s, flags=_re.M)
assert 'replaces=(linux-cachyos' not in s and 'provides+=(linux-cachyos' not in s
s = _re.sub(
    r'    # Replace LTO kernel with the default kernel\n    if _is_lto_kernel; then\n    fi',
    '    # Standalone bespoke kernel package for HP 250 G6 2XZ15ES',
    s,
)

# Force -march=goldmont -mtune=goldmont (and Rust target-cpu=goldmont) instead of x86-64-v2.
hook = '''    ### HP 250 G6 2XZ15ES (Board 832E / Pentium N4200 Goldmont) Bespoke Overrides
    echo "Patching arch/x86/Makefile for -march=goldmont -mtune=goldmont..."
    python3 - <<'PYGOLD'
import pathlib

mk = pathlib.Path("arch/x86/Makefile")
text = mk.read_text()
old_c = "        KBUILD_CFLAGS +=-march=x86-64-v$(CONFIG_X86_64_VERSION)"
new_c = "        KBUILD_CFLAGS += -march=goldmont -mtune=goldmont"
old_r = "        KBUILD_RUSTFLAGS += -Ctarget-cpu=x86-64-v$(CONFIG_X86_64_VERSION)"
new_r = "        KBUILD_RUSTFLAGS += -Ctarget-cpu=goldmont"
assert old_c in text, f"Missing arch/x86/Makefile anchor: {old_c}"
assert old_r in text, f"Missing arch/x86/Makefile anchor: {old_r}"
text = text.replace(old_c, new_c, 1).replace(old_r, new_r, 1)
mk.write_text(text)
PYGOLD
    grep -q 'march=goldmont' arch/x86/Makefile
    if [[ -f scripts/Makefile.autofdo ]] && ! grep -q "sample-profile-use-profi" scripts/Makefile.autofdo; then
        sed -i '/CFLAGS_AUTOFDO_CLANG += -fprofile-sample-use=/s|$| -fno-sample-profile-use-profi|' scripts/Makefile.autofdo
        sed -i '/KBUILD_LDFLAGS += --mllvm=-enable-fs-discriminator=true/s|$| --mllvm=-sample-profile-use-profi=false|' scripts/Makefile.autofdo
    fi
    echo "Applying HP 250 G6 2XZ15ES zero-overhead bespoke kernel config..."
    scripts/config \\
        -e EXPERT -e PROCESSOR_SELECT \\
        -d MAXSMP -d CPUMASK_OFFSTACK --set-val NR_CPUS 4 \\
        -d KERNEL_ZSTD -e KERNEL_LZ4 \\
        -d CPU_MITIGATIONS \\
        -d MITIGATION_PAGE_TABLE_ISOLATION -d MITIGATION_RETPOLINE -d MITIGATION_RETHUNK \\
        -d MITIGATION_UNRET_ENTRY -d MITIGATION_CALL_DEPTH_TRACKING -d MITIGATION_IBPB_ENTRY \\
        -d MITIGATION_IBRS_ENTRY -d MITIGATION_MDS -d MITIGATION_MMIO_STALE_DATA \\
        -d MITIGATION_L1TF -d MITIGATION_RETBLEED -d MITIGATION_SPECTRE_V1 \\
        -d MITIGATION_SPECTRE_V2 -d MITIGATION_SRBDS -d MITIGATION_SSB \\
        -d MITIGATION_VMSCAPE -d MITIGATION_SPECTRE_BHI -d MITIGATION_GDS \\
        -d MITIGATION_RFDS -d MITIGATION_TAA -d MITIGATION_SRSO \\
        -d MITIGATION_SLS -d MITIGATION_ITS -d MITIGATION_TSA \\
        -d STACKPROTECTOR -d STACKPROTECTOR_STRONG -d FORTIFY_SOURCE \\
        -d FTRACE -d FUNCTION_TRACER -d DYNAMIC_FTRACE -d FUNCTION_GRAPH_TRACER \\
        -d STACK_TRACER -d FPROBE -d FTRACE_SYSCALLS -d KPROBES -d KPROBES_ON_FTRACE -d UPROBES \\
        -d INIT_ON_ALLOC_DEFAULT_ON -d INIT_ON_FREE_DEFAULT_ON \\
        -d HARDENED_USERCOPY -d HARDENED_USERCOPY_DEFAULT_ON \\
        -d AUDIT -d AUDITSYSCALL -d SECURITY_SELINUX -d SECURITY_APPARMOR \\
        -d SECURITY_SMACK -d SECURITY_TOMOYO -d SECURITY_LOADPIN -d SECURITY_SAFESETID -d SECURITY_LOCKDOWN_LSM \\
        --set-str LSM landlock,yama \\
        -d PREEMPT_DYNAMIC -d SLUB_DEBUG -d SLAB_FREELIST_HARDENED -d SLAB_FREELIST_RANDOM -d KFENCE \\
        -d RANDOMIZE_BASE -d RANDOMIZE_MEMORY \\
        -d SCHEDSTATS -d LRU_GEN_STATS -d BSD_PROCESS_ACCT -d TASKSTATS -d ZSMALLOC_STAT -d LOCK_EVENT_COUNTS -d X86_CPA_STATISTICS -d CMA_SYSFS -d MODULE_SRCVERSION_ALL -e COREDUMP -e ELF_CORE \\
        -d DEBUG_INFO_BTF -d DEBUG_INFO_BTF_MODULES -d SCHED_CLASS_EXT \\
        -d EFI_PSTORE -d PSTORE -d PSTORE_DEFLATE_COMPRESS -d ACPI_APEI -d TMPFS_QUOTA -d QUOTA -d CIFS -d CIFS_DEBUG -d FW_LOADER_COMPRESS_XZ -d XZ_DEC_X86 \\
        -d NUMA -d HYPERVISOR_GUEST -d PARAVIRT -d XEN -d KVM_GUEST -d HYPERV -d VIRTUALIZATION \\
        -d CPU_SUP_AMD -d CPU_SUP_HYGON -d CPU_SUP_CENTAUR -d CPU_SUP_ZHAOXIN -d X86_MCE_AMD -d AMD_IOMMU -d PERF_EVENTS_AMD_BRS \\
        -d BTRFS_FS -d NTFS_FS -d NTFS3_FS -d HIBERNATION -d ZSWAP -d KSM -d HUGETLBFS \\
        -d NVME_CORE -d BLK_DEV_NVME -d NVME_MULTIPATH -d NVME_AUTH -d NVME_HOST_AUTH -d NVME_KEYRING \\
        -d BLK_WBT -d BLK_WBT_MQ -d MTD -d MTD_SPI_NOR \\
        -d ZRAM_BACKEND_842 -d ZRAM_BACKEND_DEFLATE -d ZRAM_BACKEND_LZ4HC -d ZRAM_BACKEND_LZO \\
        -d ZRAM_WRITEBACK -d ZRAM_MEMORY_TRACKING -d ZRAM_TRACK_ENTRY_ACTIME -d ZRAM_MULTI_COMP \\
        --set-str ZRAM_DEF_COMP lz4 -e ZRAM_DEF_COMP_LZ4 -d ZRAM_DEF_COMP_ZSTD \\
        -d DRM_XE -d DRM_I915_PXP -d DRM_I915_CAPTURE_ERROR -d DRM_I915_DP_TUNNEL \\
        -d IWLWIFI_DEBUG -d IWLWIFI_DEBUGFS -d IWLWIFI_DEVICE_TRACING \\
        -d IOSCHED_BFQ -d MQ_IOSCHED_KYBER -d MQ_IOSCHED_ADIOS \\
        -d SND_SOC_SOF_TOPLEVEL -d SND_SOC_SOF -d SND_SOC_INTEL_AVS -d SND_SOC_INTEL_SST_TOPLEVEL -d SND_SOC_INTEL_MACH -d SOUNDWIRE \\
        -d SND_HDA_CODEC_ALC260 -d SND_HDA_CODEC_ALC262 -d SND_HDA_CODEC_ALC268 -d SND_HDA_CODEC_ALC662 -d SND_HDA_CODEC_ALC680 \\
        -d SND_HDA_CODEC_ALC861 -d SND_HDA_CODEC_ALC861VD -d SND_HDA_CODEC_ALC880 -d SND_HDA_CODEC_ALC882 \\
        -d SND_HDA_CODEC_HDMI_ATI -d SND_HDA_CODEC_HDMI_TEGRA -d SND_HDA_CODEC_HDMI_NVIDIA_MCP \\
        --set-val SND_HDA_POWER_SAVE_DEFAULT 0 --set-val SND_HDA_PREALLOC_SIZE 2048 \\
        -d MPTCP -d BT_HCIBTUSB_RTL -d BT_HCIBTUSB_MTK -d BT_HCIBTUSB_BCM -d BT_HCIBTUSB_QCOM -d BT_HCIUART -d BT_BNEP -d BT_RTL -d BT_MTK -d BT_BCM -d BT_INTEL_PCIE \\
        -d CPU_IDLE_GOV_LADDER -d CPU_IDLE_GOV_HALTPOLL -d CPU_IDLE_GOV_MENU -d CPU_IDLE_GOV_NAP \\
        -d AGP -d MACINTOSH_DRIVERS -d SURFACE_PLATFORMS -d CHROME_PLATFORMS -d PCI_IOV -d STAGING \\
        -d USB4 -d TYPEC -d KALLSYMS_ALL -d WQ_POWER_EFFICIENT_DEFAULT -d KEXEC -d KEXEC_FILE -d KEXEC_HANDOVER \\
        -d CRYPTO_USER_API -d CRYPTO_USER_API_HASH -d CRYPTO_USER_API_SKCIPHER -d CRYPTO_USER_API_RNG -d CRYPTO_USER_API_AEAD \\
        -d TRANSPARENT_HUGEPAGE_SHMEM_HUGE_ADVISE -e TRANSPARENT_HUGEPAGE_SHMEM_HUGE_WITHIN_SIZE \\
        -d PM_DEBUG -d PM_SLEEP_DEBUG -d PM_TRACE -d PM_TRACE_RTC -d ACPI_DEBUG -d BLK_DEBUG_FS -d CMA_DEBUGFS -d IDLE_PAGE_TRACKING \\
        -d BT_DEBUGFS -d CFG80211_DEBUGFS -d MAC80211_DEBUGFS -d FW_LOADER_DEBUG -d INPUT_PCSPKR -d INPUT_MOUSEDEV \\
        -d INTEL_MEI_HDCP -d INTEL_MEI_PXP -d I2C_NVIDIA_GPU -d INTEL_POWERCLAMP

    # Built-in SATA AHCI + ext4 + FAT + PS/2 + SMBus + Goldmont ucode + HP 832E hardware modules
    scripts/config \\
        -e GENERIC_CPU -d X86_NATIVE_CPU -d MZEN4 --set-val X86_64_VERSION 2 \\
        -e CPU_IDLE_GOV_TEO -e PERF_EVENTS -e INPUT_UINPUT \\
        -e ATA -e SATA_AHCI -e SCSI -e BLK_DEV_SD \\
        -e EXT4_FS -e EXT4_FS_SECURITY -e FAT_FS -e VFAT_FS \\
        -e NLS_CODEPAGE_437 -e NLS_ASCII -e NLS_UTF8 \\
        -e SERIO_I8042 -e KEYBOARD_ATKBD -e MOUSE_PS2 -e MOUSE_PS2_SYNAPTICS -e MOUSE_PS2_SYNAPTICS_SMBUS \\
        -e I2C_I801 -e I2C_SMBUS -m RMI4_CORE -m RMI4_SMB -e RMI4_F03 -e RMI4_F11 -e RMI4_F12 -e RMI4_F30 -e RMI4_2D_SENSOR \\
        -e CRYPTO_AES_NI_INTEL -e CRYPTO_SHA256 -e CRYPTO_GCM -e CRYPTO_CCM \\
        -e ZRAM -e ZSMALLOC -e ZRAM_BACKEND_LZ4 -d ZRAM_BACKEND_ZSTD \\
        -e PINCTRL_BROXTON -e SENSORS_CORETEMP -e X86_PKG_TEMP_THERMAL -e HWMON -e LEDS_CLASS \\
        -e X86_PLATFORM_DRIVERS_HP -m HP_WMI -m HP_BIOSCFG -m WIRELESS_HOTKEY -m ACPI_WMI -m WMI_BMOF -m ACPI_VIDEO \\
        -m INTEL_RAPL_CORE -m INTEL_RAPL -m INTEL_PMC_CORE -m MFD_INTEL_PMC_BXT -m INTEL_PUNIT_IPC -m INTEL_TELEMETRY \\
        -m DPTF_POWER -m INT340X_THERMAL -m INTEL_MEI -m INTEL_MEI_ME \\
        -e WLAN_VENDOR_INTEL -m IWLWIFI -m IWLMVM \\
        -m BT_HCIBTUSB -m BT_INTEL -m BT_HIDP -m UHID \\
        -m USB_XHCI_HCD -m USB_XHCI_PCI -m USB_STORAGE -m USB_UAS -m HID -m HID_GENERIC -m USB_HID \\
        -m EXFAT_FS -m FUSE_FS -m TUN -m WIREGUARD -m BLK_DEV_LOOP -m RFKILL \\
        -m SOUND -m SND -m SND_PCM -m SND_TIMER -m SND_HRTIMER -m SND_SEQUENCER -m SND_SEQ_DEVICE -m SND_SEQ_DUMMY \\
        -m SND_HDA -m SND_HDA_CORE -m SND_HDA_INTEL -m SND_HDA_GENERIC \\
        -m SND_HDA_CODEC_REALTEK -m SND_HDA_CODEC_REALTEK_LIB -m SND_HDA_CODEC_ALC269 \\
        -m SND_HDA_CODEC_HDMI -m SND_HDA_CODEC_HDMI_GENERIC -m SND_HDA_CODEC_HDMI_SIMPLE -m SND_HDA_CODEC_HDMI_INTEL \\
        -m SND_HDA_SCODEC_COMPONENT \\
        -m DRM -m DRM_I915 -e FB_EFI -e DRM_FBDEV_EMULATION \\
        --set-str EXTRA_FIRMWARE "intel-ucode/06-5c-09" --set-str EXTRA_FIRMWARE_DIR "/usr/lib/firmware" \\
        -e PREEMPT_LAZY -d PREEMPT -e DRM_PANIC --set-str DRM_PANIC_SCREEN kmsg \\
        -d CPU_FREQ_DEFAULT_GOV_PERFORMANCE -e CPU_FREQ_DEFAULT_GOV_SCHEDUTIL \\
        -e UCLAMP_TASK -e UCLAMP_TASK_GROUP -e TCP_CONG_BBR3 -e NET_SCH_FQ \\
        -d X86_FRED -d X86_USER_SHADOW_STACK -d X86_INTEL_MEMORY_PROTECTION_KEYS -d X86_CPU_RESCTRL -d X86_BUS_LOCK_DETECT \\
        -d INTEL_HFI_THERMAL -d INTEL_TURBO_MAX_3 -d X86_INTEL_TSX_MODE_AUTO -e X86_INTEL_TSX_MODE_OFF \\
        -d X86_KERNEL_IBT -d FINEIBT -d INIT_STACK_ALL_ZERO -e INIT_STACK_NONE \\
        -d IOMMU_DEFAULT_DMA_LAZY -d IOMMU_DEFAULT_DMA_STRICT -e IOMMU_DEFAULT_PASSTHROUGH -d INTEL_IOMMU \\
        -d MD -d BLK_DEV_MD -d BLK_DEV_DM -d DM_CRYPT -d DM_INTEGRITY \\
        -d SCHED_AUTOGROUP -d SCHED_STACK_END_CHECK -e PSI -e PSI_DEFAULT_DISABLED \\
        -d MODULE_COMPRESS -d MODULE_COMPRESS_ALL -d MODULE_COMPRESS_ZSTD \\
        -d MODULE_SIG -d MODULE_SIG_ALL -d INTEGRITY -d INTEGRITY_PLATFORM_KEYRING -d LOAD_UEFI_KEYS -d DEBUG_FS -d CHECK_WX -d DYNAMIC_DEBUG -d PRINTK_INDEX -d GDB_SCRIPTS -d PCIE_DW_DEBUGFS -d OVMF_DEBUG_LOG -d DRM_CLIENT_LOG -d DYNAMIC_DEBUG_CORE -d TRACE_GPU_MEM -d SHRINKER_DEBUG -d DEBUG_RODATA_TEST -d DEBUG_MEMORY_INIT -d DEBUG_WX -d PTDUMP -d X86_DECODER_SELFTEST -d WATCHDOG \\
        -d VIRT_CPU_ACCOUNTING_GEN -e TICK_CPU_ACCOUNTING -e IRQ_TIME_ACCOUNTING \\
        -e DETECT_HUNG_TASK -e MAGIC_SYSRQ -e KALLSYMS -e IKCONFIG_PROC -e USER_NS -e CGROUP_DMEM \\
        -e BLK_CGROUP_IOCOST -d BLK_CGROUP_IOLATENCY -e MQ_IOSCHED_DEADLINE \\
        -d RUST -d TCG_TPM -d EDAC -d X86_SGX -d QUOTA -d AUTOFS_FS -d SERIAL_8250 \\
        -d WLAN_VENDOR_ADMTEK -d WLAN_VENDOR_ATH -d WLAN_VENDOR_ATMEL -d WLAN_VENDOR_BROADCOM \\
        -d WLAN_VENDOR_INTERSIL -d WLAN_VENDOR_MARVELL -d WLAN_VENDOR_MEDIATEK -d WLAN_VENDOR_MICROCHIP \\
        -d WLAN_VENDOR_MORSEMICRO -d WLAN_VENDOR_NXP -d WLAN_VENDOR_PURELIFI -d WLAN_VENDOR_RALINK \\
        -d WLAN_VENDOR_REALTEK -d WLAN_VENDOR_RSI -d WLAN_VENDOR_SILABS -d WLAN_VENDOR_ST \\
        -d WLAN_VENDOR_TI -d WLAN_VENDOR_ZYDAS -d WLAN_VENDOR_QUANTENNA \\
        -d ETHERNET -d NETWORK_FILESYSTEMS -d MEDIA_SUPPORT -d SND_SOC \\
        -e NETFILTER -e NETFILTER_ADVANCED -m NF_TABLES -e NF_TABLES_INET -e NF_TABLES_IPV4 -e NF_TABLES_IPV6 \\
        -m NF_CONNTRACK -e NF_CONNTRACK_MARK -e NF_CONNTRACK_ZONES -m NF_NAT \\
        -m NFT_CT -m NFT_NAT -m NFT_MASQ -m NF_REJECT_IPV4 -m NF_REJECT_IPV6 -m NFT_REJECT -m NFT_REJECT_INET \\
        -m NFT_FIB_INET -m NFT_FIB_IPV4 -m NFT_FIB_IPV6 -m NFT_SOCKET -m NFT_LIMIT \\
        -e CGROUP_NET_CLASSID -e SOCK_CGROUP_DATA -e IP_MULTIPLE_TABLES -e IPV6_MULTIPLE_TABLES \\
        -d OVERLAY_FS -d BRIDGE -d VETH -d IP_NF_IPTABLES -d IP6_NF_IPTABLES -d NFT_COMPAT \\
        -d X86_PLATFORM_DRIVERS_DELL -d X86_PLATFORM_DRIVERS_UNIWILL -d MELLANOX_PLATFORM \\
        -d USB_EHCI_HCD -d USB_OHCI_HCD -d USB_UHCI_HCD -d USB_SERIAL -d CDROM -d ISO9660_FS -d UDF_FS \\
        -d RD_GZIP -d RD_ZSTD -d RD_BZIP2 -d RD_LZMA -d RD_XZ -d RD_LZO -d XZ_DEC \\
        -d DEVMEM -d VGA_CONSOLE -d DRM_SIMPLEDRM -d SYSFB_SIMPLEFB -d SND_DEBUG -d SND_HDA_INPUT_BEEP \\
        -e SND_PROC_FS -d PINCTRL_AMD -d PINCTRL_BAYTRAIL -d PINCTRL_CHERRYVIEW -d PINCTRL_CANNONLAKE \\
        -d X86_AMD_PSTATE -d CPU_FREQ_GOV_ONDEMAND -d CPU_FREQ_GOV_CONSERVATIVE -d CPU_FREQ_GOV_USERSPACE \\
        -d THERMAL_GOV_FAIR_SHARE -d THERMAL_GOV_BANG_BANG -d THERMAL_GOV_POWER_ALLOCATOR
    __HP250_DEBUG_INFO_LINE__

    ### Rewrite configuration'''

hook = hook.replace(
    '__HP250_DEBUG_INFO_LINE__',
    'scripts/config -d DEBUG_INFO_DWARF5 -e DEBUG_INFO_NONE' if build_dbg == 'no' else '# -dbg mode: keep DWARF5',
)
if enable_rust == 'yes':
    hook = hook.replace('-d RUST ', '-e RUST ', 1)
assert '    ### Rewrite configuration' in s
s = s.replace('    ### Rewrite configuration', hook, 1)

if enable_rust == 'yes' and 'if compgen -G "rust/*.rmeta" 1>/dev/null; then' in s:
    s = s.replace(
        '    if compgen -G "rust/*.rmeta" 1>/dev/null; then\n        install -Dt "$builddir/rust" -m644 rust/*.rmeta\n    fi',
        '    if compgen -G "rust/*.rmeta" 1>/dev/null; then\n        install -Dt "$builddir/rust" -m644 rust/*.rmeta\n    fi\n    [ -f rust/Makefile ] && install -Dt "$builddir/rust" -m644 rust/Makefile || true\n    [ -f rust/target.json ] && install -Dt "$builddir/rust" -m644 rust/target.json || true\n    if compgen -G "rust/exports_*" 1>/dev/null; then\n        install -Dt "$builddir/rust" -m644 rust/exports_*\n    fi',
        1,
    )

_ko_zstd = "find \"$pkgdir\" -name '*.ko' -exec zstd --rm -19 -T0 {} +"
if _ko_zstd in s:
    s = s.replace(_ko_zstd, ": # HP 250 G6: modules stay uncompressed")

if enable_rust != 'yes' and "\nbuild() {\n" in s and "libmimalloc.so" not in s:
    s = s.replace(
        "\nbuild() {\n",
        '\nbuild() {\n    if [[ -r /usr/lib/libmimalloc.so ]]; then _hp_prev_ld="${LD_PRELOAD-}"; export LD_PRELOAD="/usr/lib/libmimalloc.so${_hp_prev_ld:+:$_hp_prev_ld}"; trap \'if [[ -n "${_hp_prev_ld:-}" ]]; then export LD_PRELOAD="$_hp_prev_ld"; else unset LD_PRELOAD; fi; trap - RETURN\' RETURN; fi\n',
        1,
    )

p.write_text(s)
PY

TMP_AVAIL_G="$(LC_ALL=C df -BG --output=avail /tmp | awk 'NR==2{gsub(/G/,""); print $1+0}')"
MIN_TMP_G=10
[[ "$BUILD_DBG" == "yes" ]] && MIN_TMP_G=18
if (( TMP_AVAIL_G >= MIN_TMP_G )); then
  export BUILDDIR="/tmp/hp250g6-makepkg"
  mkdir -p "$BUILDDIR"
  echo "hp250g6-kernel: build stays in RAM ($BUILDDIR, ${TMP_AVAIL_G}G free on /tmp)"
else
  echo "ERROR: /tmp has only ${TMP_AVAIL_G}G free (<${MIN_TMP_G}G). Refusing NVMe build to protect SSD life." >&2
  exit 1
fi

export PKGDEST="/tmp/hp250g6-pkgdest"
mkdir -p "$PKGDEST"
rm -f "$PKGDEST"/linux-hp250g6-2xz15es-*.pkg.tar.zst

cleanup_build() {
  rm -rf "/tmp/hp250g6-makepkg/linux-hp250g6-2xz15es"
}
trap cleanup_build EXIT

cd "$KDIR"
while IFS= read -r _fpr; do
  [[ -n "$_fpr" ]] || continue
  if ! gpg --list-keys "$_fpr" >/dev/null 2>&1; then
    gpg --keyserver hkps://keys.openpgp.org --recv-keys "$_fpr" \
      || gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys "$_fpr" \
      || echo "WARNING: failed to import PGP key $_fpr" >&2
  fi
done < <(bash -c 'source ./PKGBUILD 2>/dev/null; printf "%s\n" "${validpgpkeys[@]}"')
updpkgsums

# Stage 1: prepare() only + strict .config audit
ionice -c 2 -n 6 nice -n 10 makepkg -o -s --noconfirm --cleanbuild
SRC_BASE="$BUILDDIR/linux-hp250g6-2xz15es"
CFG="$(find "$SRC_BASE/src" -mindepth 2 -maxdepth 2 -name .config -print -quit)"
[[ -f "$CFG" ]] || { echo "ERROR: no prepared .config under $SRC_BASE/src" >&2; exit 1; }

python3 - "$KDIR/PKGBUILD" "$CFG" "$KNOWN_OK" <<'PY'
import pathlib, re, shlex, sys

pkgb, cfgp, okp = sys.argv[1:4]
s = pathlib.Path(pkgb).read_text()
hook = s.split('### HP 250 G6 2XZ15ES', 1)[1].split('### Rewrite configuration', 1)[0]
hook = hook.replace('\\\n', ' ')
want = {}
for line in hook.splitlines():
    line = line.strip()
    if not line.startswith('scripts/config'):
        continue
    t = shlex.split(line)[1:]
    i = 0
    while i < len(t):
        op = t[i]
        if op in ('-e', '-d', '-m'):
            want[t[i + 1]] = {'-e': 'y', '-d': 'n', '-m': 'm'}[op]
            i += 2
        elif op in ('--set-val', '--set-str'):
            want[t[i + 1]] = ('=' + t[i + 2])
            i += 3
        else:
            i += 1
have = {}
for l in pathlib.Path(cfgp).read_text().splitlines():
    m = re.match(r'^CONFIG_([A-Za-z0-9_]+)=(.*)$', l)
    if m:
        have[m.group(1)] = m.group(2)
ok = set()
p = pathlib.Path(okp)
if p.exists():
    ok = {x.split('#')[0].strip() for x in p.read_text().splitlines() if x.split('#')[0].strip()}
bad, soft = [], []
for k, w in sorted(want.items()):
    h = have.get(k)
    if w == 'n':
        if h in ('y', 'm'):
            (soft if k in ok else bad).append(f'{k}: want n, got {h}')
    elif w == 'y':
        if h != 'y':
            (soft if k in ok else bad).append(f'{k}: want y, got {h or "absent"}')
    elif w == 'm':
        if h not in ('m', 'y'):
            (soft if k in ok else bad).append(f'{k}: want m, got {h or "absent"}')
    else:
        v = w[1:]
        if h is None or h.strip('"') != v.strip('"'):
            (soft if k in ok else bad).append(f'{k}: want {v}, got {h}')
print(f'=== .config verify: {len(want)} requested symbols, {len(bad)} mismatches, {len(soft)} known-ok ===')
for x in soft:
    print('  known-ok:', x)
for x in bad:
    print('  MISMATCH:', x)
y = sum(1 for v in have.values() if v == 'y')
mm = sum(1 for v in have.values() if v == 'm')
print(f'=== resulting .config: {y} =y, {mm} =m ({cfgp}) ===')
sys.exit(1 if bad else 0)
PY

if [[ "$CONFIG_ONLY" == "yes" ]]; then
  echo "=== --config-only OK: $CFG ==="
  exit 0
fi

# Stage 2: compile and package in RAM
ionice -c 2 -n 6 nice -n 10 makepkg -e -f --noconfirm --clean

resolve_one_pkg() {
  local pat="$1"
  local matches=()
  shopt -s nullglob
  # shellcheck disable=SC2206
  matches=( $pat )
  shopt -u nullglob
  if [[ ${#matches[@]} -ne 1 || ! -f "${matches[0]}" ]]; then
    echo "ERROR: expected exactly 1 package for '$pat', found ${#matches[@]}" >&2
    exit 1
  fi
  printf '%s\n' "${matches[0]}"
}

PKG_MAIN="$(resolve_one_pkg "$PKGDEST/linux-hp250g6-2xz15es-[0-9]*.pkg.tar.zst")"
PKG_HDR="$(resolve_one_pkg "$PKGDEST/linux-hp250g6-2xz15es-headers-[0-9]*.pkg.tar.zst")"
PKGS_TO_INST=("$PKG_MAIN" "$PKG_HDR")
if [[ "$BUILD_DBG" == "yes" ]]; then
  PKG_DBG="$(resolve_one_pkg "$PKGDEST/linux-hp250g6-2xz15es-dbg-[0-9]*.pkg.tar.zst")"
  PKGS_TO_INST+=("$PKG_DBG")
fi

# Ensure fakeroot produced root-owned files in .MTREE
for _pkg in "${PKGS_TO_INST[@]}"; do
  if bsdtar -xOf "$_pkg" .MTREE | gzip -dc 2>/dev/null | awk '/uid=1000/{f=1} END{exit !f}'; then
    echo "ERROR: $_pkg has uid=1000 in .MTREE (fakeroot failed)!" >&2
    exit 1
  fi
done

# Ironclad Goldmont AVX/AVX2 gate on built modules (Pentium N4200 has no AVX/AVX2)
GATE_DIR="/tmp/hp250g6-avx-gate"
rm -rf "$GATE_DIR"
mkdir -p "$GATE_DIR"
bsdtar -xf "$PKG_MAIN" -C "$GATE_DIR" --include='*/i915.ko' --include='*/rmi_smbus.ko' --include='*/snd-hda-intel.ko' --include='*/iwlwifi.ko'
avx_hits="$(
  find "$GATE_DIR" -name '*.ko' -exec llvm-objdump -d {} + \
    | awk '/\t(vmov|vpxor|vpadd|vbroadcast|vzeroupper|vperm|vblend|vfmadd|vsubp|vaddp|vmulp)/{c++; if (c<=10) print} END{if (c>0) exit 9}' \
    || true
)"
rm -rf "$GATE_DIR"
if [[ -n "$avx_hits" ]]; then
  echo "ERROR: AVX/AVX2 instructions detected in HP 250 G6 kernel modules!" >&2
  printf '%s\n' "$avx_hits" >&2
  exit 1
fi
echo "GOLDMONT_AVX_GATE=PASS (0 AVX/AVX2 instructions in i915/rmi_smbus/snd-hda-intel/iwlwifi)"

echo "=== Built packages ready in $PKGDEST (NOT installed on UX581GV) ==="
ls -lh "${PKGS_TO_INST[@]}"
