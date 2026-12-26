#!/usr/bin/env bash
set -euo pipefail
pkill -x "HuixinAgentNotch" 2>/dev/null || true
rm -rf "$HOME/Applications/HuixinAgentNotch.app"
echo "已卸载 ~/Applications/HuixinAgentNotch.app（配置文件保留在 ~/.config/huixin-agent-notch/）"
