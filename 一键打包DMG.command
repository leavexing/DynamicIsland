#!/bin/bash
cd "$(dirname "$0")"

./make-dmg.sh
STATUS=$?

echo
if [ $STATUS -ne 0 ]; then
    echo "打包失败——把上面的报错文字发给我即可。"
fi
echo
read -n 1 -s -r -p "按任意键关闭这个窗口…"
echo
