#!/bin/sh
# Xcode Run Script（主 App，最後一步）：刪掉主 App 自己那份 SmoothInputCore 資源包（詞庫、語言模型等 .bin，約 50 MiB），
# 主 App 改讀內嵌鍵盤擴充功能裡的那份（Core 的 CoreResources）。鍵盤擴充功能裡沒有時保留，不刪。
NAME=SmoothInputCore_SmoothInputCore.bundle
APP="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}"
if [ ! -d "${APP}/PlugIns/SmoothKeyboardExtension.appex/${NAME}" ]; then
  echo "warning: 鍵盤擴充功能裡沒有 ${NAME}，保留主 App 那份"
  exit 0
fi
rm -rf "${APP}/${NAME}"
