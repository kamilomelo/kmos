#!/usr/bin/env bash
# Validate shared branding assets and the Windows snippet mapping offline.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
python3 - "$repo" <<'PY'
import pathlib, struct, sys, xml.etree.ElementTree as ET

root = pathlib.Path(sys.argv[1])
for brand in ('km-works', 'km-robota', 'km-instructio'):
    folder = root / 'assets/branding' / brand
    png = (folder / 'wallpaper.png').read_bytes()
    assert png[:8] == b'\x89PNG\r\n\x1a\n', brand
    assert png[12:16] == b'IHDR' and struct.unpack('>II', png[16:24]) == (3840, 2400), brand
    assert png[25] == 6, f'{brand} is not an RGBA PNG'
    assert ET.parse(folder / 'dashboard.svg').getroot().tag == '{http://www.w3.org/2000/svg}svg'

manual = (root / 'platforms/windows/windows_setup.md').read_text()
fast = (root / 'platforms/windows/win_fast_track.md').read_text()
for text in (manual, fast):
    assert 'assets/branding/$brand/wallpaper.png' in text
    assert all(name in text for name in ('KM-WorKs', 'KM-RoBoTa', 'KM-instructIO'))
assert fast.index('winget --version') < fast.index('Company: 1 KM-WorKs') < fast.index('PHASE 1: Optional disk resize')
print('Three RGBA PNGs, SVG icons, and both Windows company choices: OK (static).')
PY

temp_base=${TMPDIR:-/tmp}
[[ -d /tmp/opencode ]] && temp_base=/tmp/opencode
fixture=$(mktemp -d "$temp_base/kmos-brand-XXXXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
for brand in km-works km-robota km-instructio; do
  (
    export kmos_KDE_BRAND="$brand"
    # shellcheck disable=SC1091
    source "$repo/platforms/archlinux/desktop/kde/kmos-kde-post.sh"
    MOUNT_POINT="$fixture/$brand"
    stage_repo_assets
    install_kmos_dashboard_icon
    cmp "$ASSET_WALLPAPER" "$MOUNT_POINT$TARGET_WALLPAPER"
    cmp "$ASSET_DASHBOARD_ICON" "$MOUNT_POINT/usr/share/icons/hicolor/scalable/apps/kmos-dashboard.svg"
    [[ $(< "$MOUNT_POINT/usr/share/kmos/company") == "$brand" ]]
  )
done
printf 'Selected Arch wallpaper and dashboard icon staged for all three companies (fixtures only).\n'
