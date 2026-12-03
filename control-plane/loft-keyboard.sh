#!/usr/bin/env bash
# loft-keyboard — configure and start the onboard touch keyboard on i3
# dashboard hosts. Installed to /usr/local/bin by the calavera bootstrap and
# run by the i3 config at login.
#
# Settings are applied on every start, before onboard reads them. The Loft
# layout and theme are deployed to onboard's user data dir by the bootstrap.
set -u

data="${XDG_DATA_HOME:-$HOME/.local/share}/onboard"
height=420

# Firefox only reports focus over AT-SPI with toolkit accessibility on.
gsettings set org.gnome.desktop.interface toolkit-accessibility true

# Hidden until a text field takes focus; no tray icon. Auto-show is
# unconditional: no tablet-mode gating, no pause after a hardware key press.
gsettings set org.onboard start-minimized true
gsettings set org.onboard show-status-icon false
gsettings set org.onboard.auto-show enabled true
gsettings set org.onboard.auto-show tablet-mode-detection-enabled false
gsettings set org.onboard.auto-show hide-on-key-press false

# Floating over the bottom edge of the fullscreen dashboard. Undocked,
# force-to-top makes the window override-redirect: i3 never manages it, so it
# stays above fullscreen firefox and a tap never makes it the active window
# (that deactivates firefox, and MA's search sheet closes after one key).
# Fixed in place: no move/resize handles, no repositioning away from the
# focused field.
gsettings set org.onboard.window docking-enabled false
gsettings set org.onboard.window force-to-top true
gsettings set org.onboard.window window-handles ''
gsettings set org.onboard.lockdown disable-touch-handles true
gsettings set org.onboard.auto-show reposition-method-floating none
read -r width screen_h < <(xrandr --current |
  sed -n 's/^Screen 0:.* current \([0-9]*\) x \([0-9]*\),.*/\1 \2/p')
if [[ -n "${screen_h:-}" ]]; then
  gsettings set org.onboard.window.landscape x 0
  gsettings set org.onboard.window.landscape y "$(( screen_h - height ))"
  gsettings set org.onboard.window.landscape width "$width"
  gsettings set org.onboard.window.landscape height "$height"
else
  echo "loft-keyboard: no screen size from xrandr; keeping onboard geometry" >&2
fi

# Loft layout (digits, letters, Shift, Backspace, Space) and flat dark theme.
# Theme tracking would swap the theme to follow the GTK theme.
gsettings set org.onboard layout "${data}/layouts/Loft.onboard"
gsettings set org.onboard system-theme-tracking-enabled false
gsettings set org.onboard theme "${data}/themes/Loft.theme"

# Mobile-style Shift: one tap capitalises the next letter, a double tap locks.
gsettings set org.onboard.keyboard sticky-key-behavior "{'LFSH': 'dblclick'}"

exec onboard
