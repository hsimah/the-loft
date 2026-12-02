#!/usr/bin/env bash
# loft-keyboard — configure and start the onboard touch keyboard on i3
# dashboard hosts. Installed to /usr/local/bin by the calavera bootstrap and
# run by the i3 config at login.
#
# Settings are applied on every start, before onboard reads them. The Loft
# layout and theme are deployed to onboard's user data dir by the bootstrap.
set -u

data="${XDG_DATA_HOME:-$HOME/.local/share}/onboard"

# Firefox only reports focus over AT-SPI with toolkit accessibility on.
gsettings set org.gnome.desktop.interface toolkit-accessibility true

# Hidden until a text field takes focus; no tray icon.
gsettings set org.onboard start-minimized true
gsettings set org.onboard show-status-icon false
gsettings set org.onboard.auto-show enabled true

# Docked along the bottom edge. i3 hides docks behind fullscreen windows, so
# loft-dashboard keeps firefox tiled.
gsettings set org.onboard.window docking-enabled true
gsettings reset org.onboard.window force-to-top
gsettings set org.onboard.window.landscape dock-height 420

# Loft layout (digits, letters, Shift, Backspace, Space) and flat dark theme.
# Theme tracking would swap the theme to follow the GTK theme.
gsettings set org.onboard layout "${data}/layouts/Loft.onboard"
gsettings set org.onboard system-theme-tracking-enabled false
gsettings set org.onboard theme "${data}/themes/Loft.theme"

# Mobile-style Shift: one tap capitalises the next letter, a double tap locks.
gsettings set org.onboard.keyboard sticky-key-behavior "{'LFSH': 'dblclick'}"

exec onboard
