#!/bin/zsh
set -e
cd -- "${0:A:h}"
export PATH="$HOME/.local/bin:/Library/Frameworks/Python.framework/Versions/3.13/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
python3 native/install.py
echo
echo '安装完成。请在 Dia 扩展管理页打开开发者模式，加载上面显示的 extension_folder。'
echo '此步骤仅安装本机连接组件，不会启用或切换任何线路。'
read -r '?按回车关闭…'
