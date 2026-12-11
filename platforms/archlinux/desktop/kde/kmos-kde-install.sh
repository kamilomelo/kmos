#!/bin/bash
# kmos KDE Install
# Copyright (c) 2026 Kamilo Melo, KM-RoBoTa
# SPDX-License-Identifier: MIT

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." >/dev/null 2>&1 && pwd)"
MOUNT_POINT="/mnt"
METAPACKAGE_ROOT_DIR="$REPO_ROOT/packages/metapackages"
METAPACKAGE_RAW_ROOT_URL="https://raw.githubusercontent.com/kamilomelo/kmos/main/platforms/archlinux/packages/metapackages"
# The live-system upgrader requires the checked-out manifests; the ISO can
# still fetch published manifests when launched without a full checkout.
KDE_LOCAL_MANIFESTS_ONLY="${KDE_LOCAL_MANIFESTS_ONLY:-no}"
KDE_POST_INSTALLER_URL="https://raw.githubusercontent.com/kamilomelo/kmos/main/platforms/archlinux/desktop/kde/kmos-kde-post.sh"
KDE_PROFILE="${kmos_KDE_PROFILE:-full}"
INSTALL_AUR="${kmos_INSTALL_AUR:-yes}"
AUR_HELPER="${kmos_AUR_HELPER:-paru}"
PACMAN_RETRIES="${kmos_PACMAN_RETRIES:-4}"

UI_RESET=""
UI_BOLD=""
UI_DIM=""
UI_HEADER=""
UI_INFO=""
UI_SUCCESS=""
UI_WARN=""
UI_DANGER=""
SUCCESS_ICON="▸"
FINAL_SUCCESS_ICON="✔"

KDE_PACKAGES=()
declare -a RESOLVED_METAPACKAGES=()
declare -a SELECTED_METAPACKAGES=()

init_ui() {
  if [[ -t 2 && "${TERM:-dumb}" != "dumb" ]]; then
    UI_RESET=$'\033[0m'
    UI_BOLD=$'\033[1m'
    UI_DIM=$'\033[2m'
    UI_HEADER=$'\033[34m'
    UI_INFO=$'\033[37m'
    UI_SUCCESS=$'\033[32m'
    UI_WARN=$'\033[33m'
    UI_DANGER=$'\033[31m'
  fi

  if [[ "${TERM:-}" == "linux" || "${ASCII_UI:-${kmos_ASCII_UI:-0}}" == "1" ]]; then
    SUCCESS_ICON=">"
    FINAL_SUCCESS_ICON="OK"
  fi
}

log() {
  printf '%s\n' "$*" >&2
}

info() {
  printf '%b%s%b\n' "${UI_INFO}${UI_BOLD}" "$*" "$UI_RESET" >&2
}

warn() {
  printf '%bWARNING:%b %s\n' "${UI_WARN}${UI_BOLD}" "$UI_RESET" "$*" >&2
}

success() {
  printf '%b%s%b %s\n' "$UI_SUCCESS" "$SUCCESS_ICON" "$UI_RESET" "$*" >&2
}

final_success() {
  printf '\n%b%s%b %s\n\n' "$UI_SUCCESS" "$FINAL_SUCCESS_ICON" "$UI_RESET" "$*" >&2
}

die() {
  printf '%bERROR:%b %s\n' "${UI_DANGER}${UI_BOLD}" "$UI_RESET" "$*" >&2
  exit 1
}

detail() {
  local key="$1"
  local value="$2"
  printf '  %b%-14s%b %s\n' "$UI_DIM" "$key" "$UI_RESET" "$value" >&2
}

print_banner() {
  printf '\n' >&2
  printf '%b%s%b\n' "${UI_HEADER}${UI_BOLD}" "kmos KDE Install" "$UI_RESET" >&2
  log "Lean KDE Plasma desktop layer for an existing kmos minimal install."
}

run_with_retry() {
  local attempts="$1"
  shift
  local try=1
  local delay=4

  while ((try <= attempts)); do
    if "$@"; then
      return 0
    fi
    if ((try == attempts)); then
      break
    fi
    warn "Command failed (attempt $try/$attempts). Retrying in ${delay}s..."
    sleep "$delay"
    ((try += 1))
  done

  return 1
}

ask_yes_no() {
  local prompt="$1"
  local default="${2:-}"
  local answer=""

  while true; do
    if [[ "$default" == "yes" ]]; then
      read -r -p "$prompt [Y/n]: " answer
      answer="${answer:-Y}"
    elif [[ "$default" == "no" ]]; then
      read -r -p "$prompt [y/N]: " answer
      answer="${answer:-N}"
    else
      read -r -p "$prompt [y/n]: " answer
    fi

    case "$answer" in
      [Yy]*) return 0 ;;
      [Nn]*) return 1 ;;
      *) warn "Please answer yes or no." ;;
    esac
  done
}

require_root() {
  ((EUID == 0)) && return
  command -v sudo >/dev/null 2>&1 || die "Root access is required, but sudo is not installed."
  info "Root access is needed for KDE installation; sudo will prompt for your password."
  exec sudo -- "$(readlink -f -- "${BASH_SOURCE[0]}")" "$@"
}

require_tools() {
  local missing=()
  local tools=(arch-chroot basename cat chmod chown cp find findmnt grep head install mkdir runuser sed sort)
  local tool=""

  for tool in "${tools[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    die "Missing required tools: ${missing[*]}"
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --target)
        shift
        [[ $# -gt 0 ]] || die "--target requires a mount point."
        MOUNT_POINT="$1"
        ;;
      --profile)
        shift
        [[ $# -gt 0 ]] || die "--profile requires a value."
        KDE_PROFILE="$1"
        ;;
      *)
        die "Unknown argument: $1"
        ;;
    esac
    shift
  done

  case "$KDE_PROFILE" in
    full|noapps|custom) ;;
    *)
      die "Unknown KDE profile: $KDE_PROFILE (allowed: full, noapps, custom)"
      ;;
  esac
  if [[ "$KDE_PROFILE" == custom && -z "${kmos_INSTALL_AUR+x}" ]]; then
    INSTALL_AUR=no
  fi
}

verify_target() {
  findmnt -rn --mountpoint "$MOUNT_POINT" >/dev/null 2>&1 || die "$MOUNT_POINT is not mounted."
  [[ -d "$MOUNT_POINT/etc" ]] || die "$MOUNT_POINT does not look like an installed system."
}

select_kde_metapackages() {
  case "$KDE_PROFILE" in
    custom)
      KDE_LOCAL_MANIFESTS_ONLY=yes
      local selector="$SCRIPT_DIR/kmos-kde-package-select.sh"
      [[ -r "$selector" ]] || die 'Local KDE selector missing.'
      # shellcheck disable=SC1090
      source "$selector"
      read -r -a SELECTED_KDE_METAPACKAGES <<< "${kmos_KDE_METAPACKAGES:-}"
      read -r -a EXTRA_KDE_PACKAGES <<< "${kmos_KDE_EXTRA_PACKAGES:-}"
      validate_kde_selection || die 'Invalid custom KDE selection.'
      SELECTED_METAPACKAGES=(kmos-kde-base kmos-kde-apps kmos-desktop-productivity "${SELECTED_KDE_METAPACKAGES[@]}")
      ;;
    noapps)
      INSTALL_AUR="no"
      SELECTED_METAPACKAGES=(
        kmos-kde-noapps
      )
      ;;
    full)
      SELECTED_METAPACKAGES=(
        kmos-audio
        kmos-browsers
        kmos-devices
        kmos-docs
        kmos-filesystems
        kmos-fonts
        kmos-graphics
        kmos-kde-base
        kmos-kde-multimedia
        kmos-kde-utils
        kmos-maintenance
        kmos-network
        kmos-privacy
      )
      ;;
    *)
      die "Unknown KDE profile: $KDE_PROFILE"
      ;;
  esac
}

load_kde_metapackages() {
  local metapackage=""
  local pkgbuild=""

  KDE_PACKAGES=()
  RESOLVED_METAPACKAGES=()
  for metapackage in "${SELECTED_METAPACKAGES[@]}"; do
    pkgbuild="$(get_metapackage_pkgbuild "$metapackage")"
    resolve_metapackage_depends "$pkgbuild"
  done
  mapfile -t KDE_PACKAGES < <(printf '%s\n' "${KDE_PACKAGES[@]}" | sort -u)
  if [[ "$KDE_PROFILE" == custom ]]; then
    KDE_PACKAGES+=("${EXTRA_KDE_PACKAGES[@]}")
    mapfile -t KDE_PACKAGES < <(printf '%s\n' "${KDE_PACKAGES[@]}" | sort -u)
  fi
  [[ ${#KDE_PACKAGES[@]} -gt 0 ]] || die "KDE metapackage has no dependencies."

  detail "Profile" "$KDE_PROFILE"
  detail "AUR" "$INSTALL_AUR"
  if [[ "$INSTALL_AUR" == "yes" ]]; then
    detail "AUR helper" "$AUR_HELPER"
  fi
  detail "Metapackages" "${SELECTED_METAPACKAGES[*]}"
  detail "Packages" "${#KDE_PACKAGES[@]}"
}

missing_kde_packages() {
  local package
  for package in "${KDE_PACKAGES[@]}"; do
    arch-chroot "$MOUNT_POINT" pacman -Si -- "$package" >/dev/null 2>&1 || printf '%s\n' "$package"
  done
}

append_unique() {
  local -n values_ref="$1"
  local value="$2"
  local current=""

  for current in "${values_ref[@]}"; do
    [[ "$current" == "$value" ]] && return 0
  done

  values_ref+=("$value")
}

metapackage_relative_path_for_name() {
  case "$1" in
    kmos-audio) printf 'desktop-shared/audio/PKGBUILD\n' ;;
    kmos-browsers) printf 'desktop-shared/browsers/PKGBUILD\n' ;;
    kmos-desktop-productivity) printf 'desktop-shared/productivity/PKGBUILD\n' ;;
    kmos-kamilo-productivity) printf 'desktop-shared/kamilo/PKGBUILD\n' ;;
    kmos-devices) printf 'desktop-shared/devices/PKGBUILD\n' ;;
    kmos-docs) printf 'desktop-shared/docs/PKGBUILD\n' ;;
    kmos-filesystems) printf 'desktop-shared/filesystems/PKGBUILD\n' ;;
    kmos-fonts) printf 'desktop-shared/fonts/PKGBUILD\n' ;;
    kmos-graphics) printf 'desktop-shared/graphics/PKGBUILD\n' ;;
    kmos-maintenance) printf 'desktop-shared/maintenance/PKGBUILD\n' ;;
    kmos-network) printf 'desktop-shared/network/PKGBUILD\n' ;;
    kmos-privacy) printf 'desktop-shared/privacy/PKGBUILD\n' ;;
    kmos-kde-base) printf 'kde/base/PKGBUILD\n' ;;
    kmos-kde-apps) printf 'kde/apps/PKGBUILD\n' ;;
    kmos-kde-multimedia) printf 'kde/multimedia/PKGBUILD\n' ;;
    kmos-kde-plasma) printf 'kde/base/plasma/PKGBUILD\n' ;;
    kmos-kde-noapps) printf 'kde/noapps/PKGBUILD\n' ;;
    kmos-kde-utils) printf 'kde/utils/PKGBUILD\n' ;;
    *)
      return 1
      ;;
  esac
}

get_metapackage_pkgbuild() {
  local pkgname="$1"
  local relative_path="${2:-}"
  local local_path=""
  local remote_url=""
  local fetched_path=""

  if [[ -z "$relative_path" ]]; then
    relative_path="$(metapackage_relative_path_for_name "$pkgname")" || die "Unknown kmos metapackage: $pkgname"
  fi

  local_path="$METAPACKAGE_ROOT_DIR/$relative_path"
  if [[ -r "$local_path" ]]; then
    printf '%s\n' "$local_path"
    return 0
  fi

  if [[ "$KDE_LOCAL_MANIFESTS_ONLY" == yes ]]; then
    die "Local metapackage missing: $relative_path"
  fi

  remote_url="$METAPACKAGE_RAW_ROOT_URL/$relative_path"
  fetched_path="/tmp/${pkgname}.PKGBUILD"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$remote_url" -o "$fetched_path" || die "Could not fetch kmos metapackage: $pkgname"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$fetched_path" "$remote_url" || die "Could not fetch kmos metapackage: $pkgname"
  else
    die "Metapackage $pkgname not found locally and neither curl nor wget is available."
  fi

  printf '%s\n' "$fetched_path"
}

resolve_metapackage_depends() {
  local pkgbuild="$1"
  local pkgname=""
  local dependency=""
  local -a depends=()
  local dep_pkgbuild=""

  pkgname="$(source "$pkgbuild"; printf '%s\n' "$pkgname")"
  [[ -n "$pkgname" ]] || die "Could not read pkgname from $pkgbuild"

  for dependency in "${RESOLVED_METAPACKAGES[@]}"; do
    [[ "$dependency" == "$pkgname" ]] && return 0
  done
  RESOLVED_METAPACKAGES+=("$pkgname")

  mapfile -t depends < <(source "$pkgbuild"; printf '%s\n' "${depends[@]}")

  for dependency in "${depends[@]}"; do
    [[ -n "$dependency" ]] || continue
    if [[ "$dependency" == kmos-* ]]; then
      dep_pkgbuild="$(get_metapackage_pkgbuild "$dependency")"
      resolve_metapackage_depends "$dep_pkgbuild"
    else
      append_unique KDE_PACKAGES "$dependency"
    fi
  done
}

run_target_pacman_without_packagekit_hook() {
  local pacman_cmd="$1"
  local hookdir="/var/cache/kmos/empty-hooks"

  arch-chroot "$MOUNT_POINT" mkdir -p "$hookdir"
  arch-chroot "$MOUNT_POINT" bash -lc "pacman --disable-download-timeout --hookdir '$hookdir' $pacman_cmd"
}

install_kde_packages() {
  local missing
  missing=$(missing_kde_packages)
  [[ -z "$missing" ]] || die "KDE packages unavailable in target repositories: ${missing//$'\n'/ }. No package transaction attempted."
  if ! run_target_pacman_without_packagekit_hook "-S --needed --noconfirm ${KDE_PACKAGES[*]}"; then
    missing=$(missing_kde_packages)
    [[ -z "$missing" ]] || die "KDE packages unavailable in target repositories: ${missing//$'\n'/ }. Retrying will not help."
    run_with_retry "$((PACMAN_RETRIES - 1))" run_target_pacman_without_packagekit_hook "-S --needed --noconfirm ${KDE_PACKAGES[*]}" \
      || die "KDE package install failed after ${PACMAN_RETRIES} attempts."
  fi
  success "KDE packages installed."
}

install_kde_assets() {
  local metapackage=""
  local pkgbuild=""
  local relative_path=""

  for metapackage in "${RESOLVED_METAPACKAGES[@]}"; do
    relative_path="$(metapackage_relative_path_for_name "$metapackage")" || continue
    pkgbuild="$(get_metapackage_pkgbuild "$metapackage" "$relative_path")"
    install -Dm0644 "$pkgbuild" "$MOUNT_POINT/usr/share/kmos/metapackages/$relative_path"
  done
}

remove_optional_kwallet_helpers() {
  local package=""
  local installed=()

  for package in kwalletmanager ksshaskpass; do
    if arch-chroot "$MOUNT_POINT" pacman -Q "$package" >/dev/null 2>&1; then
      installed+=("$package")
    fi
  done

  if [[ ${#installed[@]} -gt 0 ]]; then
    run_target_pacman_without_packagekit_hook "-Rns --noconfirm ${installed[*]}" || warn "Could not remove optional KWallet helper packages."
  fi
}

preserve_kwallet_backend() {
  if [[ "$KDE_PROFILE" == custom ]]; then
    info 'Custom KDE selection: preserving user-selected KWallet helpers.'
    return 0
  fi
  remove_optional_kwallet_helpers
  success "KWallet backend preserved for Secret Service clients."
}

read_wpa_value() {
  local key="$1"
  local file="$2"

  sed -n "s/^[[:space:]]*$key=\"\\(.*\\)\"[[:space:]]*$/\\1/p" "$file" | sed 's/\\"/"/g; s/\\\\/\\/g' | head -n 1
}

write_nm_connection() {
  local interface="$1"
  local ssid="$2"
  local psk="$3"
  local hidden="$4"
  local uuid=""
  local connection_file="$MOUNT_POINT/etc/NetworkManager/system-connections/kmos-$interface.nmconnection"

  uuid="$(cat /proc/sys/kernel/random/uuid)"
  install -d -m 0700 "$MOUNT_POINT/etc/NetworkManager/system-connections"

  {
    printf '[connection]\n'
    printf 'id=kmos Wi-Fi %s\n' "$ssid"
    printf 'uuid=%s\n' "$uuid"
    printf 'type=wifi\n'
    printf 'interface-name=%s\n' "$interface"
    printf 'autoconnect=true\n'
    printf '\n'
    printf '[wifi]\n'
    printf 'mode=infrastructure\n'
    printf 'ssid=%s\n' "$ssid"
    [[ "$hidden" == "1" ]] && printf 'hidden=true\n'
    printf '\n'
    printf '[wifi-security]\n'
    printf 'auth-alg=open\n'
    printf 'key-mgmt=wpa-psk\n'
    printf 'psk=%s\n' "$psk"
    printf '\n'
    printf '[ipv4]\n'
    printf 'method=auto\n'
    printf '\n'
    printf '[ipv6]\n'
    printf 'method=auto\n'
  } > "$connection_file"

  chmod 600 "$connection_file"
}

migrate_wifi_to_networkmanager() {
  local conf=""
  local interface=""
  local ssid=""
  local psk=""
  local hidden="0"
  local migrated=0

  for conf in "$MOUNT_POINT"/etc/wpa_supplicant/wpa_supplicant-*.conf; do
    [[ -e "$conf" ]] || continue
    interface="${conf##*/wpa_supplicant-}"
    interface="${interface%.conf}"
    ssid="$(read_wpa_value ssid "$conf")"
    psk="$(read_wpa_value psk "$conf")"
    hidden="0"
    grep -q '^[[:space:]]*scan_ssid=1' "$conf" && hidden="1"

    if [[ -z "$interface" || -z "$ssid" || -z "$psk" ]]; then
      warn "Could not migrate Wi-Fi config: $conf"
      continue
    fi

    write_nm_connection "$interface" "$ssid" "$psk" "$hidden"
    arch-chroot "$MOUNT_POINT" systemctl disable "wpa_supplicant@$interface.service" "dhcpcd@$interface.service" >/dev/null 2>&1 || true
    migrated=1
  done

  if ((migrated == 1)); then
    success "Wi-Fi migrated to NetworkManager system connection."
  else
    warn "No existing Wi-Fi config was migrated to NetworkManager."
  fi
}

enable_kde_services() {
  if arch-chroot "$MOUNT_POINT" pacman -Q networkmanager >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl disable iwd.service >/dev/null 2>&1 || true
    arch-chroot "$MOUNT_POINT" systemctl disable dhcpcd.service >/dev/null 2>&1 || true
    arch-chroot "$MOUNT_POINT" systemctl enable NetworkManager.service
  fi

  if arch-chroot "$MOUNT_POINT" pacman -Q sddm >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl enable sddm.service
    arch-chroot "$MOUNT_POINT" systemctl set-default graphical.target >/dev/null 2>&1 || true
  fi

  if arch-chroot "$MOUNT_POINT" pacman -Q bluez >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl enable bluetooth.service
  fi

  if arch-chroot "$MOUNT_POINT" pacman -Q cups >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl enable cups.service
  fi

  if arch-chroot "$MOUNT_POINT" pacman -Q pipewire >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl --global enable pipewire.socket
  fi

  if arch-chroot "$MOUNT_POINT" pacman -Q pipewire-pulse >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl --global enable pipewire-pulse.socket
  fi

  if arch-chroot "$MOUNT_POINT" pacman -Q wireplumber >/dev/null 2>&1; then
    arch-chroot "$MOUNT_POINT" systemctl --global enable wireplumber.service
  fi

  success "Desktop services enabled."
}

get_aur_builder_user() {
  local username=""
  local uid=""
  local home=""

  while IFS=: read -r username _ uid _ _ home _; do
    [[ "$uid" =~ ^[0-9]+$ ]] || continue
    ((uid >= 1000)) || continue
    [[ "$home" == /home/* ]] || continue
    [[ -d "$MOUNT_POINT$home" ]] || continue
    printf '%s\n' "$username"
    return 0
  done < "$MOUNT_POINT/etc/passwd"

  return 1
}

bootstrap_paru() {
  local builder_user=""
  local sudoers_file="$MOUNT_POINT/etc/sudoers.d/10-kmos-paru-bootstrap"
  local aur_root=""

  [[ "$INSTALL_AUR" == "yes" ]] || return 0

  builder_user="$(get_aur_builder_user)" || {
    warn "Could not find a normal user for AUR helper installation."
    return 1
  }
  aur_root="/home/$builder_user/.kaur"

  if arch-chroot "$MOUNT_POINT" bash -lc "command -v paru >/dev/null 2>&1 && paru --version >/dev/null 2>&1"; then
    return 0
  fi

  arch-chroot "$MOUNT_POINT" mkdir -p "$aur_root"
  arch-chroot "$MOUNT_POINT" rm -rf "$aur_root/paru-bin" "$aur_root/paru"
  arch-chroot "$MOUNT_POINT" chown -R "$builder_user:$builder_user" "/home/$builder_user/.kaur"

  install -Dm0440 /dev/stdin "$sudoers_file" <<EOF
$builder_user ALL=(ALL:ALL) NOPASSWD: /usr/bin/pacman
EOF

  if arch-chroot "$MOUNT_POINT" runuser -u "$builder_user" -- bash -lc "git clone https://aur.archlinux.org/paru-bin.git '$aur_root/paru-bin'"; then
    if arch-chroot "$MOUNT_POINT" runuser -u "$builder_user" -- bash -lc "cd '$aur_root/paru-bin' && makepkg -si --noconfirm --needed --clean --cleanbuild"; then
      if arch-chroot "$MOUNT_POINT" bash -lc "command -v paru >/dev/null 2>&1 && paru --version >/dev/null 2>&1"; then
        rm -f "$sudoers_file"
        success "paru-bin bootstrapped for KDE install."
        return 0
      fi
      warn "paru-bin installed but is not runnable on this target. Falling back to source build."
    fi
  else
    warn "Could not clone paru-bin from AUR. Falling back to source build."
  fi
  arch-chroot "$MOUNT_POINT" pacman -Rns --noconfirm paru-bin paru-bin-debug >/dev/null 2>&1 || true

  if ! arch-chroot "$MOUNT_POINT" pacman -S --needed --noconfirm rust; then
    rm -f "$sudoers_file"
    warn "Could not install temporary Rust build packages for paru."
    return 1
  fi
  arch-chroot "$MOUNT_POINT" runuser -u "$builder_user" -- bash -lc "git clone https://aur.archlinux.org/paru.git '$aur_root/paru'" || {
    rm -f "$sudoers_file"
    warn "Could not clone paru from AUR."
    return 1
  }
  if ! arch-chroot "$MOUNT_POINT" runuser -u "$builder_user" -- bash -lc "cd '$aur_root/paru' && makepkg -si --noconfirm --needed --clean --cleanbuild"; then
    rm -f "$sudoers_file"
    warn "Could not build/install paru."
    return 1
  fi

  rm -f "$sudoers_file"
  if [[ "$KDE_PROFILE" != custom ]]; then
    arch-chroot "$MOUNT_POINT" pacman -Rns --noconfirm rust >/dev/null 2>&1 || warn "Could not remove temporary Rust build packages."
  fi
  success "paru bootstrapped for KDE install."
}

bootstrap_yay() {
  local builder_user=""
  local sudoers_file="$MOUNT_POINT/etc/sudoers.d/10-kmos-yay-bootstrap"
  local aur_root=""

  [[ "$INSTALL_AUR" == "yes" ]] || return 0

  builder_user="$(get_aur_builder_user)" || {
    warn "Could not find a normal user for AUR helper installation."
    return 1
  }
  aur_root="/home/$builder_user/.kaur"

  if arch-chroot "$MOUNT_POINT" bash -lc "command -v yay >/dev/null 2>&1 && yay --version >/dev/null 2>&1"; then
    return 0
  fi

  arch-chroot "$MOUNT_POINT" mkdir -p "$aur_root"
  arch-chroot "$MOUNT_POINT" rm -rf "$aur_root/yay-bin"
  arch-chroot "$MOUNT_POINT" chown -R "$builder_user:$builder_user" "/home/$builder_user/.kaur"

  install -Dm0440 /dev/stdin "$sudoers_file" <<EOF
$builder_user ALL=(ALL:ALL) NOPASSWD: /usr/bin/pacman
EOF

  arch-chroot "$MOUNT_POINT" runuser -u "$builder_user" -- bash -lc "git clone https://aur.archlinux.org/yay-bin.git '$aur_root/yay-bin'" || {
    rm -f "$sudoers_file"
    warn "Could not clone yay-bin from AUR."
    return 1
  }
  if ! arch-chroot "$MOUNT_POINT" runuser -u "$builder_user" -- bash -lc "cd '$aur_root/yay-bin' && makepkg -si --noconfirm --needed --clean --cleanbuild"; then
    rm -f "$sudoers_file"
    warn "Could not install yay-bin."
    return 1
  fi
  if ! arch-chroot "$MOUNT_POINT" bash -lc "command -v yay >/dev/null 2>&1 && yay --version >/dev/null 2>&1"; then
    rm -f "$sudoers_file"
    warn "yay-bin installed but yay is not runnable on this target."
    return 1
  fi

  rm -f "$sudoers_file"
  success "yay-bin bootstrapped for KDE install."
}

bootstrap_aur_helper() {
  case "$AUR_HELPER" in
    paru) bootstrap_paru ;;
    yay) bootstrap_yay ;;
    *) warn "Unknown AUR helper: $AUR_HELPER"; return 1 ;;
  esac
}

run_kde_post_installer() {
  local local_installer="$SCRIPT_DIR/kmos-kde-post.sh"
  local fetched_installer="/tmp/kmos-kde-post.sh"
  local fetched_helper="/tmp/kmos-sddm-background-maintain.sh"

  if [[ -f "$local_installer" ]]; then
    kmos_INSTALL_AUR="$INSTALL_AUR" kmos_AUR_HELPER="$AUR_HELPER" kmos_KDE_BRAND="${kmos_KDE_BRAND:-km-works}" \
      kmos_KDE_AUR_PACKAGES="${kmos_KDE_AUR_PACKAGES:-}" \
      bash "$local_installer" --target "$MOUNT_POINT" --profile "$KDE_PROFILE"
    return 0
  fi

  [[ "$KDE_PROFILE" != custom ]] || die 'Custom KDE post-install requires the local script; refusing a remote fallback.'

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$KDE_POST_INSTALLER_URL" -o "$fetched_installer" || die "Could not fetch KDE post installer."
    curl -fsSL "https://raw.githubusercontent.com/kamilomelo/kmos/main/platforms/archlinux/desktop/kde/kmos-sddm-background-maintain.sh" -o "$fetched_helper" || die "Could not fetch SDDM maintenance helper."
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$fetched_installer" "$KDE_POST_INSTALLER_URL" || die "Could not fetch KDE post installer."
    wget -qO "$fetched_helper" "https://raw.githubusercontent.com/kamilomelo/kmos/main/platforms/archlinux/desktop/kde/kmos-sddm-background-maintain.sh" || die "Could not fetch SDDM maintenance helper."
  else
    die "KDE post installer not found locally and neither curl nor wget is available."
  fi

  kmos_INSTALL_AUR="$INSTALL_AUR" kmos_AUR_HELPER="$AUR_HELPER" kmos_KDE_BRAND="${kmos_KDE_BRAND:-km-works}" bash "$fetched_installer" --target "$MOUNT_POINT" --profile "$KDE_PROFILE"
}

main() {
  init_ui
  parse_args "$@"
  print_banner
  require_root "$@"
  require_tools
  verify_target
  select_kde_metapackages
  load_kde_metapackages
  install_kde_packages
  install_kde_assets
  preserve_kwallet_backend
  migrate_wifi_to_networkmanager
  enable_kde_services
  bootstrap_aur_helper || warn "AUR helper bootstrap skipped; continuing without AUR packages."
  run_kde_post_installer
  final_success "KDE desktop layer installed. Reboot when ready."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
