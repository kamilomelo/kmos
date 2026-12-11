#!/usr/bin/env bash
# Selection is mocked: no user prompts, root escalation or pacman operations.
# shellcheck disable=SC1090,SC1091,SC2329
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
script="$repo/platforms/archlinux/desktop/kde/kmos-headless-to-kde.sh"
grep -Fq '"$SCRIPT_DIR/kmos-kde-finish.sh" --apply --all-users --from-upgrade' "$script"
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
"$script" --help > "$fixture/help"
grep -Fq 'Usage: ./platforms/archlinux/desktop/kde/kmos-headless-to-kde.sh' "$fixture/help"
grep -Fq -- '--install --select' "$fixture/help"
(
  source "$script"
  install_layer() { printf '%s\n' "$1"; }
  main
) > "$fixture/default-mode"
[[ $(cat "$fixture/default-mode") == custom ]]
(
  source "$script"
  read_selector_line() { printf -v "$1" '%s' ''; }
  select_live_packages
  [[ ${SELECTED_KDE_METAPACKAGES[*]} == kmos-kamilo-productivity ]]
  [[ ${#EXTRA_KDE_PACKAGES[@]} == 0 ]]
) > "$fixture/default-selection" 2>&1
grep -Fq 'Kamilo productivity? [Y/n]:' "$fixture/default-selection"
if grep -Fq 'Mandatory: shared Arch tools' "$fixture/default-selection"; then
  printf 'Verbose package explanation remains in the installer prompt.\n' >&2; exit 1
fi

(
  source "$script"
  command() {
    if [[ "$1" == -v && "$2" == fzf ]]; then return 1; fi
    builtin command "$@"
  }
  input=0
  read_selector_line() {
    ((input += 1))
    if ((input == 1)); then printf -v "$1" '%s' 'y';
    else printf -v "$1" '%s' 'firefox'; fi
  }
  select_live_packages
  [[ ${SELECTED_KDE_METAPACKAGES[*]} == kmos-kamilo-productivity ]]
  [[ ${EXTRA_KDE_PACKAGES[*]} == firefox ]]
  resolve_kde_packages custom "${SELECTED_KDE_METAPACKAGES[@]}"
  printf '%s\n' "${EXTRA_KDE_PACKAGES[@]}"
) > "$fixture/selected" 2> "$fixture/selection-details"
grep -Fxq firefox "$fixture/selected"
grep -Fxq plasma-desktop "$fixture/selected"
if (
  source "$script"
  command() {
    if [[ "$1" == -v && "$2" == fzf ]]; then return 1; fi
    builtin command "$@"
  }
  SELECTED_KDE_METAPACKAGES=(kmos-invalid)
  validate_kde_selection
) > "$fixture/invalid-output" 2>&1; then
  printf 'Invalid optional metapackage was accepted.\n' >&2; exit 1
fi
grep -Fq 'Unknown optional group: kmos-invalid' "$fixture/invalid-output"
if (
  source "$script"
  command() {
    if [[ "$1" == -v && "$2" == fzf ]]; then return 1; fi
    builtin command "$@"
  }
  input=0
  read_selector_line() {
    ((input += 1))
    if ((input == 1)); then printf -v "$1" '%s' '';
    else printf -v "$1" '%s' 'kmos-unknown'; fi
  }
  select_live_packages
) > "$fixture/invalid-package" 2>&1; then
  printf 'Unknown kmos package was accepted as a repository package.\n' >&2; exit 1
fi
grep -Fq 'Invalid repository package: kmos-unknown' "$fixture/invalid-package"

(
  source "$script"
  preflight() { :; }
  kde_profile_present() { return 1; }
  upgrade_in_progress() { return 1; }
  package_installed() { return 1; }
  panel_template_available() { :; }
  choose_company_brand() { printf 'km-works\n'; }
  require_root() { [[ "$*" == '--install --select' ]]; }
  guided_upgrade_user() { printf 'fixture-user\n'; }
  select_live_packages() {
    SELECTED_KDE_METAPACKAGES=(kmos-kamilo-productivity)
    EXTRA_KDE_PACKAGES=(firefox)
  }
  confirm_install() { :; }
  mark_upgrade() { :; }
  clear_upgrade() { :; }
  service_state() { printf 'active\n'; }
  service_enabled() { printf 'disabled\n'; }
  stage_live_defaults() { :; }
  apply_visual_finish() { [[ $# == 0 ]] && printf 'visual-finish\n' >> "$fixture/custom-order"; }
  stage_network_for_reboot() { printf 'network-stage\n' >> "$fixture/custom-order"; }
  systemctl() { [[ "$*" == 'enable sddm.service' || "$*" == 'set-default graphical.target' ]]; }
  install() { cat > "$fixture/custom-profile"; }
  pacman() {
    [[ "$1" == -Syu && "$2" == --needed && "$3" == -- ]] || return 1
    printf '%s\n' "${@:4}" > "$fixture/custom-pacman-packages"
  }
  install_layer custom
) > "$fixture/custom-install-output" 2>&1
[[ $(cat "$fixture/custom-order") == $'visual-finish\nnetwork-stage' ]]
grep -Fq 'Choose optional KDE packages' "$fixture/custom-install-output"
grep -Fq 'KDE base, apps and Firefox' "$fixture/custom-install-output"
grep -Fq '3 ok' "$fixture/custom-install-output"
grep -Fxq firefox "$fixture/custom-pacman-packages"
grep -Fxq plasma-desktop "$fixture/custom-pacman-packages"
[[ $(cat "$fixture/custom-profile") == custom ]]
printf 'Custom KDE selector and package resolution: OK (mocked only).\n'
