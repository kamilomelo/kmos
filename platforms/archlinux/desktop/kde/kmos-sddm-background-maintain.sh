#!/usr/bin/env bash
# Restore KMOS's editable color layer after plasma-desktop replaces Breeze QML.
set -euo pipefail

patch_breeze_image_background() (
  local theme_dir=$1 backup_dir=$2 qml candidate backup
  qml=$theme_dir/Background.qml
  [[ -d $theme_dir && ! -L $theme_dir && -f $qml && ! -L $qml && -r $theme_dir/Main.qml ]] || return 1
  grep -Fq 'sceneBackgroundColor: config.color' "$theme_dir/Main.qml" || return 1
  candidate=$(mktemp "$theme_dir/.Background.qml.kmos.XXXXXXXX") || return 1
  trap 'rm -f -- "$candidate"' EXIT
  # Keep Breeze's color rectangle visible beneath transparent image pixels.
  awk '
    /name: "imageBackground"/ { image_count++; image=1 }
    /name: "colorBackground"/ { image=0 }
    image && /target: sceneColorBackground/ { next_color++; print; next }
    next_color {
      if ($0 !~ /^[[:space:]]*visible: (false|true)[[:space:]]*$/) exit 1
      sub(/visible: false/, "visible: true")
      matched++; next_color=0
    }
    { print }
    END { if (image_count != 1 || matched != 1) exit 1 }
  ' "$qml" > "$candidate" || return 1
  cmp -s -- "$candidate" "$qml" && return 0
  [[ ! -L $backup_dir ]] || return 1
  install -d -m 0700 -- "$backup_dir" || return 1
  backup=$(mktemp "$backup_dir/Background.qml.XXXXXXXX") || return 1
  cp -p -- "$qml" "$backup" || return 1
  chmod 0600 -- "$backup" || return 1
  chmod --reference="$qml" "$candidate" || return 1
  chown --reference="$qml" "$candidate" || return 1
  [[ -f $qml && ! -L $qml ]] || return 1
  mv -T -- "$candidate" "$qml" || return 1
  printf 'KMOS SDDM: restored editable color behind image; original QML: %s\n' "$backup" >&2
)

repair_managed_sddm_background() {
  local root=$1 theme="$1/usr/share/sddm/themes/breeze"
  local choice="$1/etc/sddm.conf.d/kmos-theme.conf"
  local settings="$theme/theme.conf.user" config image
  image=/opt/kmos/assets/wallpapers/kmos-wallpaper.png
  [[ -f $choice && ! -L $choice ]] &&
    cmp -s -- "$choice" <(printf '[Theme]\nCurrent=breeze\n') || {
      printf 'KMOS SDDM: theme choice is not KMOS-managed; no changes made.\n' >&2; return 1;
    }
  for config in "$root/etc/sddm.conf" "$root/etc/sddm.conf.d/"*.conf; do
    [[ $config != "$choice" && -f $config ]] || continue
    if grep -Eq '^[[:space:]]*Current[[:space:]]*=' "$config"; then
      printf 'KMOS SDDM: another theme choice exists; no changes made: %s\n' "$config" >&2
      return 1
    fi
  done
  [[ -f $root$image && ! -L $root$image && -r $root$image && ! -L $settings ]] || {
    printf 'KMOS SDDM: wallpaper missing or unsafe settings; no changes made.\n' >&2; return 1;
  }
  [[ ! -e $settings ]] || {
    [[ -f $settings ]] &&
      grep -Fxq 'type=image' "$settings" &&
      grep -Fxq "background=$image" "$settings" &&
      grep -Eq '^color=#[[:xdigit:]]{6}([[:xdigit:]]{2})?$' "$settings"
  } || {
      printf 'KMOS SDDM: customized image settings preserved; no QML changed.\n' >&2; return 1;
    }
  patch_breeze_image_background "$theme" "$root/var/backups/kmos/sddm" || {
    printf 'KMOS SDDM: unknown Breeze QML; no QML changed. Review the Plasma update.\n' >&2; return 1;
  }
  if [[ ! -e $settings ]]; then
    install -Dm0644 /dev/stdin "$settings" <<EOF
[General]
type=image
background=$image
color=#000000
EOF
  fi
}

stage_sddm_update_hook() {
  local root=$1 source=$2
  local helper="$root/usr/share/kmos/bin/kmos-sddm-background-maintain.sh"
  local hook="$root/etc/pacman.d/hooks/kmos-sddm-background.hook"
  [[ ! -L $helper && ! -L $hook ]] || return 1
  if [[ -e $helper ]]; then
    [[ -f $helper && -x $helper ]] && cmp -s -- "$source" "$helper" || return 1
  else
    install -Dm0755 -- "$source" "$helper" || return 1
  fi
  if [[ -e $hook ]]; then
    [[ -f $hook ]] && cmp -s -- "$hook" <(sddm_hook_content) || return 1
  else
    sddm_hook_content | install -Dm0644 /dev/stdin "$hook" || return 1
  fi
}

sddm_hook_content() {
  cat <<'EOF'
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = plasma-desktop

[Action]
Description = Restore KMOS SDDM color behind transparent wallpaper
When = PostTransaction
Exec = /usr/share/kmos/bin/kmos-sddm-background-maintain.sh --repair
EOF
}

main() {
  case "${1:-}" in
    --help|-h)
      (( $# == 1 )) || return 2
      printf 'Usage: ./kmos-sddm-background-maintain.sh --install|--repair|--help\n'
      return ;;
    --install|--repair) (( $# == 1 )) || return 2 ;;
    *) printf 'Usage: ./kmos-sddm-background-maintain.sh --install|--repair|--help\n' >&2; return 2 ;;
  esac
  if (( EUID != 0 )); then
    command -v sudo >/dev/null || { printf 'sudo is required to repair SDDM.\n' >&2; return 1; }
    exec sudo -- "$(readlink -f -- "${BASH_SOURCE[0]}")" "$@"
  fi
  repair_managed_sddm_background / || return 1
  if [[ $1 == --install ]]; then
    stage_sddm_update_hook / "$(readlink -f -- "${BASH_SOURCE[0]}")" || {
      printf 'KMOS SDDM: existing maintenance hook/helper differs; not replacing it.\n' >&2
      return 1
    }
    printf 'KMOS SDDM: Plasma update hook installed; no SDDM session restarted.\n'
  fi
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
