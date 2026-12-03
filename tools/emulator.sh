#!/bin/sh
# Run KOReader's desktop build at the size of a Kindle 10th gen
# (KT4, 600x800, 167 dpi) with nytxword.koplugin linked in.
# Setup lives in emulator/ (git-ignored): emulator/ko = KOReader v2026.07.1
# linux x86_64 release, emulator/home = its data folder.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# EMU_HOME picks a separate data folder, so several instances can run at once.
HOME_DIR="${EMU_HOME:-$ROOT/emulator/home}"
mkdir -p "$HOME_DIR/plugins" "$HOME_DIR/dev" "$HOME_DIR/nytxword"
ln -sfn "$ROOT/nytxword.koplugin" "$HOME_DIR/plugins/nytxword.koplugin"
export KO_HOME="$HOME_DIR"
export EMULATE_READER_W=600 EMULATE_READER_H=800 EMULATE_READER_DPI=167
# X11 so a scaled desktop does not enlarge the 600x800 window.
export SDL_VIDEO_DRIVER=x11
export NYTXWORD_DEV="$HOME_DIR/dev"
# Start the file browser in the emulator's own folder, not ~/ or ~/Downloads.
[ $# -eq 0 ] && set -- "$HOME_DIR/nytxword"
exec "$ROOT/emulator/ko/bin/koreader" "$@"
