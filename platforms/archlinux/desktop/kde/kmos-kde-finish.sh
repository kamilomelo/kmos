#!/usr/bin/env bash
# Optional, reviewable v0.9 KDE defaults for a live KMOS headless -> KDE upgrade.
# Asset paths and config writers are supplied by the sourced KDE post script.
# shellcheck disable=SC2154
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# The finishing pass runs from a complete checkout; use its pinned v6 renderer.
# shellcheck disable=SC1090,SC1091
source "$SCRIPT_DIR/../../tools/kartouche.sh"
KT_NAME='kmos KDE Finish'
KT_DESCRIPTION='Reviewable desktop defaults; existing settings need approval.'
KT_ACCENT='38;5;244'
[[ ${TERM:-} == linux ]] && KT_ACCENT=37
mode= user= home= backup_stamp= temp= changes=0 skipped=0 backup_bytes=0
system_backup_root=/var/backups/kmos
sddm_backup_dir=/var/backups/kmos/sddm
sddm_root=/
font_dir=/usr/local/share/fonts/kmos
local_passwd_file=/etc/passwd
sddm_breeze_dir=/usr/share/sddm/themes/breeze
sddm_config_dir=/etc/sddm.conf.d
sddm_main_config=/etc/sddm.conf
sddm_choice_file=$sddm_config_dir/kmos-theme.conf
sddm_wallpaper=/opt/kmos/assets/wallpapers/kmos-wallpaper.png

usage() {
  cat <<'EOF'
Usage: ./platforms/archlinux/desktop/kde/kmos-kde-finish.sh --plan
       ./platforms/archlinux/desktop/kde/kmos-kde-finish.sh --apply
       ./platforms/archlinux/desktop/kde/kmos-kde-finish.sh --plan --all-users
       ./platforms/archlinux/desktop/kde/kmos-kde-finish.sh --apply --all-users
        ./platforms/archlinux/desktop/kde/kmos-kde-finish.sh --repair-sddm
        ./platforms/archlinux/desktop/kde/kmos-kde-finish.sh --black-sddm-background

By default, finishes the invoking user's KDE settings. --all-users includes
every local regular account with a real home under /home (never root or service
accounts). --plan reads settings only. --apply prompts before replacing EACH
existing file and backs up approved replacements. Missing defaults are added;
panels, wallpaper choices, networking and packages are not changed. System-wide
defaults can affect KDE users with no personal override. No automatic reboot.
--repair-sddm changes only KMOS's managed login-theme choice and adds KMOS
 wallpaper settings when absent. It does not restart SDDM or change user settings.
 --black-sddm-background reveals the configured color behind the KMOS image
  in managed Breeze; it backs up the original Background.qml.
EOF
}

fail() { printf 'ERROR: %s\n' "$*" >&2; return 1; }

choose_user() {
  user="${1:-$(id -un)}"
  [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || { fail 'Invalid user name.'; return 1; }
  local uid
  uid=$(id -u "$user") || return 1
  ((uid >= 1000)) || { fail 'Choose a regular account, not root.'; return 1; }
  home=$(getent passwd "$user" | cut -d: -f6)
  [[ "$home" == /home/* && -d "$home" && ! -L "$home" ]] || { fail 'User home must be a real directory under /home.'; return 1; }
  safe_path "$home" || return 1
  [[ $(stat -c %u -- "$home") == "$uid" ]] || { fail "User home is not owned by $user: $home"; return 1; }
}

list_local_users() {
  local name uid account_home password gid gecos login_shell
  local -n result="$1"
  result=()
  while IFS=: read -r name password uid gid gecos account_home login_shell; do
    [[ "$uid" =~ ^[0-9]+$ ]] || continue
    if ((uid >= 1000 && uid < 65534)) && [[ "$account_home" == /home/* ]]; then
      # Account identity and home are checked before any writes, below.
      result+=("$name")
    fi
  done < "$local_passwd_file"
  ((${#result[@]} > 0)) || { fail 'No local regular users found.'; return 1; }
}

check_system() {
  [[ -r /usr/share/kmos/kde-profile ]] || { fail 'KMOS KDE upgrade has not completed.'; return 1; }
  command -v pacman >/dev/null && pacman -Qq plasma-desktop >/dev/null 2>&1 || {
    fail 'Plasma is not installed.'; return 1;
  }
}

safe_path() {
  local path="$1"
  [[ ! -L "$path" ]] || { fail "Symlink refused: $path"; return 1; }
  path="${path%/*}"
  while [[ "$path" != / && -n "$path" ]]; do
    [[ ! -L "$path" ]] || { fail "Symlink parent refused: $path"; return 1; }
    path="${path%/*}"
  done
}

ask_replace() {
  local answer
  printf 'Replace %s? [y/N]: ' "$1" >&2
  read -r answer </dev/tty || return 1
  [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]
}

backup_file() {
  local scope="$1" path="$2" dir dest
  if [[ "$scope" == user ]]; then
    dir="$home/.local/share/kmos/backups/kde-$backup_stamp"
    safe_path "$dir"
    runuser -u "$user" -- mkdir -p -- "$dir" || return 1
    runuser -u "$user" -- chmod 0700 -- "$home/.local/share/kmos/backups" "$dir" || return 1
    dest="$dir/${path#"$home"/}"
    runuser -u "$user" -- mkdir -p -- "${dest%/*}" || return 1
  else
    dir="$system_backup_root/kde-$backup_stamp"
    safe_path "$dir"
    install -d -m 0700 "$dir" || return 1
    dest="$dir/${path#/}"
    install -d -m 0700 "${dest%/*}" || return 1
  fi
  [[ ! -e "$dest" && ! -L "$dest" ]] || { fail "Backup already exists: $dest"; return 1; }
  cp -p -- "$path" "$dest" || return 1
  printf 'Saved backup: %s\n' "$dest"
}

stage_file() {
  local scope="$1" target="$2" writer="$3" sourcefile status size
  ((changes+=1))
  sourcefile="$temp/candidate-$changes"
  safe_path "$target" || return 1
  "$writer" "$sourcefile" "$target" || return 1
  if [[ -e "$target" ]]; then
    [[ -f "$target" ]] || { fail "Not a regular file: $target"; return 1; }
    if cmp -s -- "$sourcefile" "$target"; then return 0; fi
    size=$(stat -c %s -- "$target")
    ((backup_bytes+=size))
    status="existing ($size bytes; approval and backup required)"
  else
    status='missing (will add without replacing a choice)'
  fi
  printf '%s: %s\n' "$status" "$target"
  [[ "$mode" == apply ]] || return 0
  if [[ -e "$target" ]]; then
    if ! ask_replace "$target"; then ((skipped+=1)); return 0; fi
    backup_file "$scope" "$target" || return 1
  fi
  if [[ "$scope" == user ]]; then
    # Do not leave a newly created ~/.config or ~/.local tree owned by root.
    runuser -u "$user" -- mkdir -p -- "${target%/*}" || return 1
  fi
  install -Dm0644 "$sourcefile" "$target" || return 1
  [[ "$scope" != user ]] || chown "$user:" "$target"
}

write_sddm_theme() {
  cat > "$1" <<'EOF'
[Theme]
Current=breeze
EOF
}

write_sddm_background() {
  cat > "$1" <<EOF
[General]
type=image
background=$sddm_wallpaper
color=#000000
EOF
}

write_virtual_desktops() {
  if [[ -f "${2:-}" ]]; then
    command -v kwriteconfig6 >/dev/null || { fail 'kwriteconfig6 is required for safe KWin edits.'; return 1; }
    cp -- "$2" "$1" || return 1
    kwriteconfig6 --file "$1" --group Desktops --key Number 2 || return 1
    kwriteconfig6 --file "$1" --group Desktops --key Rows 2 || return 1
    kwriteconfig6 --file "$1" --group Windows --key RollOverDesktops true || return 1
    return 0
  fi
  cat > "$1" <<'EOF'
[Desktops]
Number=2
Rows=2

[Windows]
RollOverDesktops=true
EOF
}

write_kmos_konsole_color() { cp -- "$ASSET_KONSOLE_COLOR_SCHEME" "$1"; }
write_kmos_konsole_profile() { cp -- "$ASSET_KONSOLE_PROFILE" "$1"; }
write_kmos_dolphin_profile() { cp -- "$ASSET_KONSOLE_DOLPHIN_PROFILE" "$1"; }
write_kmos_kate_theme() { cp -- "$ASSET_KATE_THEME_GITHUB" "$1"; }
write_kmos_ayu_theme() { cp -- "$ASSET_KATE_THEME_AYU" "$1"; }
write_kmos_yakuake_autostart() {
  cat > "$1" <<'EOF'
[Desktop Entry]
Type=Application
Name=Yakuake
Comment=Launch Yakuake when the KDE session starts
Exec=yakuake
Terminal=false
OnlyShowIn=KDE;
X-GNOME-Autostart-enabled=false
EOF
}

stage_yakuake_skin() {
  local target=/usr/share/yakuake/skins/monochrome
  [[ -d "$ASSET_YAKUAKE_SKIN_DIR" ]] || return 0
  safe_path "$target" || return 1
  if [[ ! -e "$target" ]]; then
    printf 'missing: %s (KMOS Yakuake skin)\n' "$target"
    if [[ "$mode" == apply ]]; then cp -a -- "$ASSET_YAKUAKE_SKIN_DIR" "$target" || return 1; fi
  else
    [[ -d "$target" && ! -L "$target" ]] || { fail 'Existing Yakuake skin is not a regular directory.'; return 1; }
  fi
}

stage_fonts() {
  local family metadata url filename target count=0
  local fontdir="$font_dir"
  safe_path "$fontdir/KappaMono-Regular.ttf" || return 1
  if [[ -r "$fontdir/KappaMono-Regular.ttf" ]]; then return 0; fi
  printf 'missing: Kappa font families (download to %s without removing other fonts)\n' "$fontdir"
  [[ "$mode" != apply ]] && return 0
  command -v curl >/dev/null || { fail 'curl is needed to fetch Kappa; no package was installed.'; return 1; }
  command -v fc-cache >/dev/null || { fail 'fontconfig is needed for Kappa; no package was installed.'; return 1; }
  for family in kappa-text kappa-mark kappa-form kappa-mono kappa-spin; do
    metadata=$(curl -fsSL "https://api.github.com/repos/kamilomelo/kappa-type/contents/fonts/$family/ttf?ref=main") || return 1
    while IFS= read -r url; do
      [[ "$url" == "https://raw.githubusercontent.com/kamilomelo/kappa-type/"* ]] || continue
      filename="${url##*/}"
      [[ "$filename" =~ ^Kappa[a-zA-Z0-9_-]+\.ttf$ ]] || continue
      target="$fontdir/$filename"
      safe_path "$target" || return 1
      [[ ! -e "$target" ]] || continue
      curl -fsSL "$url" -o "$temp/$filename" || return 1
      [[ -s "$temp/$filename" ]] || { fail "Empty Kappa font: $filename"; return 1; }
      install -Dm0644 "$temp/$filename" "$target" || return 1
      ((count+=1))
    done < <(printf '%s\n' "$metadata" | grep -o 'https://raw.githubusercontent.com/[^"[:space:]]*\.ttf' || true)
  done
  [[ -s "$fontdir/KappaMono-Regular.ttf" ]] || { fail 'Kappa Mono Regular was not downloaded.'; return 1; }
  fc-cache -r >/dev/null || return 1
  fc-match -f '%{family}\n' 'Kappa Mono' | head -n 1 | grep -Fqi 'Kappa Mono' || {
    fail 'Kappa Mono is not visible to fontconfig.'; return 1;
  }
  printf 'Installed %s new Kappa fonts.\n' "$count"
}

stage_sddm_assets() {
  local source=$sddm_breeze_dir config
  [[ -d "$source" && ! -L "$source" ]] || { fail 'SDDM Breeze theme is missing.'; return 1; }
  [[ -r "$source/Main.qml" ]] || { fail 'Packaged Breeze QML is missing.'; return 1; }
  for config in "$sddm_main_config" "$sddm_config_dir"/*.conf; do
    [[ -f "$config" && "$config" != "$sddm_choice_file" ]] || continue
    if grep -Eq '^[[:space:]]*Current[[:space:]]*=' "$config"; then
      printf 'Existing SDDM theme choice in %s: leaving it untouched; KMOS theme not selected.\n' "$config"
      return 0
    fi
  done
  stage_file system "$source/theme.conf.user" write_sddm_background || return 1
  stage_file system "$sddm_choice_file" write_sddm_theme || return 1
}

repair_sddm() (
  local config existing_settings directory
  config=$sddm_choice_file
  existing_settings=$sddm_breeze_dir/theme.conf.user
  [[ -r "$sddm_breeze_dir/Main.qml" && -r "$sddm_breeze_dir/theme.conf" && ! -L "$sddm_breeze_dir" ]] \
    || { fail 'Packaged Breeze SDDM theme is unavailable; no changes made.'; return 1; }
  [[ -f "$config" && ! -L "$config" ]] \
    || { fail "No regular KMOS-owned SDDM choice at $config; no changes made."; return 1; }
  if ! grep -Fxq 'Current=breeze-kmos' "$config" && ! grep -Fxq 'Current=breeze' "$config"; then
    fail "SDDM theme choice is not KMOS-managed: $config; no changes made."
    return 1
  fi
  directory=$(mktemp -d) || return 1
  trap 'rm -rf -- "$directory"' EXIT
  write_sddm_theme "$directory/kmos-choice"
  printf '[Theme]\nCurrent=breeze-kmos\n' > "$directory/old-choice"
  if ! cmp -s -- "$config" "$directory/old-choice" && ! cmp -s -- "$config" "$directory/kmos-choice"; then
    fail "SDDM theme choice contains custom settings: $config; no changes made."
    return 1
  fi
  for config in "$sddm_main_config" "$sddm_config_dir"/*.conf; do
    [[ "$config" != "$sddm_choice_file" && -f "$config" ]] || continue
    if grep -Eq '^[[:space:]]*Current[[:space:]]*=' "$config"; then
      fail "Another SDDM theme choice exists in $config; no changes made."
      return 1
    fi
  done
  safe_path "$existing_settings" && safe_path "$sddm_choice_file" || return 1
  if [[ -e "$existing_settings" ]]; then
    [[ -f "$existing_settings" ]] || { fail 'Breeze theme settings are not a regular file.'; return 1; }
    printf 'Existing Breeze theme settings preserved: %s\n' "$existing_settings"
  elif [[ -r "$sddm_wallpaper" ]]; then
    write_sddm_background "$directory/background"
    install -Dm0644 "$directory/background" "$existing_settings" || return 1
  else
    printf 'KMOS wallpaper missing; leaving packaged Breeze background unchanged.\n'
  fi
  if ! cmp -s -- "$sddm_choice_file" "$directory/kmos-choice"; then
    install -m 0644 "$directory/kmos-choice" "$sddm_choice_file" || return 1
  fi
  if [[ -f $existing_settings && ! -L $existing_settings ]] &&
      grep -Fxq 'type=image' "$existing_settings" &&
      grep -Fxq "background=$sddm_wallpaper" "$existing_settings" &&
      grep -Eq '^color=#[[:xdigit:]]{6}([[:xdigit:]]{2})?$' "$existing_settings"; then
    black_sddm_background || return 1
  else
    printf 'KMOS image and color settings are unavailable; existing Breeze background preserved.\n' >&2
  fi
  printf 'SDDM now uses packaged Breeze. Changes take effect when the login screen next starts; no sessions were restarted.\n'
)

black_sddm_background() (
  local settings=$sddm_breeze_dir/theme.conf.user qml=$sddm_breeze_dir/Background.qml config
  [[ -f $sddm_choice_file && ! -L $sddm_choice_file ]] &&
    grep -Fxq 'Current=breeze' "$sddm_choice_file" || {
      fail 'SDDM is not using the KMOS-managed Breeze choice; no changes made.'; return 1;
    }
  for config in "$sddm_main_config" "$sddm_config_dir"/*.conf; do
    [[ $config != "$sddm_choice_file" && -f $config ]] || continue
    if grep -Eq '^[[:space:]]*Current[[:space:]]*=' "$config"; then
      fail "Another SDDM theme choice exists in $config; no changes made."
      return 1
    fi
  done
  [[ -f $settings && ! -L $settings ]] &&
    grep -Fxq 'type=image' "$settings" &&
    grep -Fxq "background=$sddm_wallpaper" "$settings" &&
    grep -Eq '^color=#[[:xdigit:]]{6}([[:xdigit:]]{2})?$' "$settings" || {
      fail 'The KMOS image and color are not configured in Breeze; no changes made.'; return 1;
    }
  safe_path "$qml" || return 1
  # The post-install writer is self-contained; source it only in this subshell.
  # shellcheck disable=SC1090
  source "$SCRIPT_DIR/kmos-kde-post.sh"
  patch_breeze_image_background "$sddm_breeze_dir" "$sddm_backup_dir" || {
    fail 'Breeze QML did not match the known image background; background QML unchanged.'; return 1;
  }
  stage_sddm_update_hook "$sddm_root" "$SCRIPT_DIR/kmos-sddm-background-maintain.sh" || {
    fail 'Existing SDDM update hook/helper differs; review it before continuing.'; return 1;
  }
  printf 'SDDM will show its configured color behind the image at its next login screen; future Plasma updates will reapply the guarded change. No session restarted.\n'
)

load_finish_assets() {
  # Source only the ISO's individual config writers, never apply_post_tweaks.
  # shellcheck disable=SC1090,SC1091
  if [[ -z "${kmos_KDE_BRAND:-}" && -r /usr/share/kmos/company ]]; then
    kmos_KDE_BRAND=$(< /usr/share/kmos/company)
    export kmos_KDE_BRAND
  fi
  source "$SCRIPT_DIR/kmos-kde-post.sh"
  MOUNT_POINT=/
}

stage_system_defaults() {
  stage_fonts || return 1
  stage_sddm_assets || return 1
  stage_file system /etc/xdg/ksplashrc write_ksplash_none || return 1
  stage_file system /etc/xdg/kscreenlockerrc write_kscreenlocker_defaults || return 1
  stage_file system /etc/skel/.config/ksplashrc write_ksplash_none || return 1
  stage_file system /etc/skel/.config/kscreenlockerrc write_kscreenlocker_defaults || return 1
  stage_file system /usr/share/konsole/kmos.colorscheme write_kmos_konsole_color || return 1
  stage_file system /etc/skel/.local/share/konsole/kmos.profile write_kmos_konsole_profile || return 1
  stage_file system /etc/skel/.local/share/konsole/kmos-dolphin.profile write_kmos_dolphin_profile || return 1
  stage_file system /etc/skel/.local/share/konsole/Default.profile write_konsole_default_profile || return 1
  stage_file system /etc/skel/.config/konsolerc write_konsole_rc || return 1
  stage_file system /etc/xdg/konsolerc write_konsole_rc || return 1
  stage_file system /etc/skel/.config/yakuakerc write_yakuake_rc || return 1
  if command -v yakuake >/dev/null; then
    stage_yakuake_skin || return 1
    stage_file system /etc/xdg/autostart/kmos-yakuake.desktop write_kmos_yakuake_autostart || return 1
  fi
  stage_file system /etc/skel/.config/dolphinrc write_dolphin_rc || return 1
  stage_file system /usr/share/org.kde.syntax-highlighting/themes/kmos-github.theme write_kmos_kate_theme || return 1
  stage_file system /usr/share/org.kde.syntax-highlighting/themes/kmos-ayu.theme write_kmos_ayu_theme || return 1
  stage_file system /etc/skel/.config/katerc write_kate_rc || return 1
  stage_file system /etc/skel/.config/kwinrc write_virtual_desktops || return 1
}

stage_user_defaults() {
  local account_cfg="$home/.config" account_data="$home/.local/share"
  stage_file user "$account_cfg/ksplashrc" write_ksplash_none || return 1
  stage_file user "$account_cfg/kscreenlockerrc" write_kscreenlocker_defaults || return 1
  stage_file user "$account_data/konsole/kmos.colorscheme" write_kmos_konsole_color || return 1
  stage_file user "$account_data/konsole/kmos.profile" write_kmos_konsole_profile || return 1
  stage_file user "$account_data/konsole/kmos-dolphin.profile" write_kmos_dolphin_profile || return 1
  stage_file user "$account_data/konsole/Default.profile" write_konsole_default_profile || return 1
  stage_file user "$account_cfg/konsolerc" write_konsole_rc || return 1
  stage_file user "$account_cfg/yakuakerc" write_yakuake_rc || return 1
  stage_file user "$account_cfg/dolphinrc" write_dolphin_rc || return 1
  stage_file user "$account_cfg/katerc" write_kate_rc || return 1
  stage_file user "$account_cfg/kwinrc" write_virtual_desktops || return 1
}

stage_defaults() {
  load_finish_assets
  stage_system_defaults || return 1
  stage_user_defaults
}

require_root_for_all_user_plan() {
  ((EUID == 0)) && return 0
  command -v sudo >/dev/null || { fail 'sudo is required to inspect every user home.'; return 1; }
  exec sudo -- "$SCRIPT_DIR/kmos-kde-finish.sh" --plan --all-users
}

main() {
  local original_user answer all_users=no from_upgrade=no account
  local -a accounts=()
  original_user="${SUDO_USER:-$(id -un)}"
  mode="${1:-}"
  case "$mode" in
    --help|-h) (( $# == 1 )) || { usage >&2; return 2; }; usage; return ;;
    --repair-sddm)
      (( $# == 1 )) || { usage >&2; return 2; }
      if ((EUID != 0)); then
        command -v sudo >/dev/null || { fail 'sudo is required for SDDM repair.'; return 1; }
        exec sudo -- "$SCRIPT_DIR/kmos-kde-finish.sh" --repair-sddm
      fi
      kt_banner 'Repair managed SDDM settings'
      repair_sddm
      return
      ;;
    --black-sddm-background)
      (( $# == 1 )) || { usage >&2; return 2; }
      if ((EUID != 0)); then
        command -v sudo >/dev/null || { fail 'sudo is required for the SDDM background.'; return 1; }
        exec sudo -- "$SCRIPT_DIR/kmos-kde-finish.sh" --black-sddm-background
      fi
      black_sddm_background
      return
      ;;
    --plan|--apply) ;;
    *) usage >&2; return 2 ;;
  esac
  if (( $# == 2 )) && [[ "$2" == --all-users ]]; then all_users=yes
  elif (( $# == 3 )) && [[ "$mode" == --apply && "$2" == --all-users && "$3" == --from-upgrade ]]; then
    all_users=yes from_upgrade=yes
  elif (( $# == 3 )) && [[ "$2" == --user ]]; then original_user="$3"
  elif (( $# != 1 )); then usage >&2; return 2
  fi
  if [[ "$all_users" == yes ]]; then
    list_local_users accounts || return 1
    for account in "${accounts[@]}"; do choose_user "$account" || return 1; done
  else
    choose_user "$original_user" || return 1
  fi
  check_system || return 1
  if [[ "$mode" == --plan && "$all_users" == yes ]]; then require_root_for_all_user_plan || return 1; fi
  if [[ "$mode" == --apply && $EUID -ne 0 ]]; then
    command -v sudo >/dev/null || { fail 'sudo is required for --apply.'; return 1; }
    if [[ "$all_users" == yes ]]; then
      if [[ "$from_upgrade" == yes ]]; then
        exec sudo -- "$SCRIPT_DIR/kmos-kde-finish.sh" --apply --all-users --from-upgrade
      fi
      exec sudo -- "$SCRIPT_DIR/kmos-kde-finish.sh" --apply --all-users
    fi
    exec sudo -- "$SCRIPT_DIR/kmos-kde-finish.sh" --apply --user "$user"
  fi
  [[ "$mode" != --apply ]] || mode=apply
  [[ "$mode" != --plan ]] || mode=plan
  backup_stamp=$(date +%Y%m%d-%H%M%S)
  temp=$(mktemp -d) || return 1
  trap 'rm -rf -- "$temp"' EXIT
  if [[ "$mode" == plan ]]; then
    kt_banner 'Read-only KDE defaults plan'
  else
    kt_banner 'Review KDE defaults'
  fi
  if [[ "$all_users" == yes ]]; then
    printf 'KMOS KDE defaults for all local regular users: %s (%s). Existing files require individual approval.\n' "${accounts[*]}" "$mode"
  else
    printf 'KMOS KDE defaults for %s (%s). Existing files require individual approval.\n' "$user" "$mode"
  fi
  if [[ "$mode" == apply && "$from_upgrade" == no ]]; then
    kt_banner 'Approve KDE defaults review'
    printf 'Type APPLY KMOS to add missing defaults and review existing files: ' >&2
    read -r answer </dev/tty || return 1
    [[ "$answer" == 'APPLY KMOS' ]] || { fail 'Cancelled without changes.'; return 1; }
  fi
  if [[ "$all_users" == yes ]]; then
    load_finish_assets
    stage_system_defaults || return 1
    for account in "${accounts[@]}"; do
      choose_user "$account" || return 1
      printf 'User: %s\n' "$user"
      stage_user_defaults || return 1
    done
  else
    stage_defaults || return 1
  fi
  if [[ "$mode" == plan ]]; then
    printf 'Maximum existing-config backup payload if you approve every replacement: %s bytes (not packages or home directories).\n' "$backup_bytes"
  fi
  printf 'Done. Skipped existing files: %s. No panels, wallpaper choices, packages or network services changed.\n' "$skipped"
  if [[ "$mode" == plan ]]; then
    kt_summary rail 'KDE defaults reviewed' ok 'No existing settings replaced' ok
  else
    local skipped_state=ok
    if ((skipped > 0)); then skipped_state=skipped; fi
    kt_summary rail 'KDE defaults reviewed' ok "Existing files skipped: $skipped" "$skipped_state"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
