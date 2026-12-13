#!/bin/bash
cd "$(dirname "$0")"

./build.sh --install
STATUS=$?

echo
if [ $STATUS -eq 0 ]; then
    echo "提示：展开灵动岛后右键，菜单里应显示「灵动岛 5.20」。"
else
    echo "构建/安装失败——把上面的报错文字发给我即可。"
fi
echo
read -n 1 -s -r -p "按任意键关闭这个窗口…"
echo
