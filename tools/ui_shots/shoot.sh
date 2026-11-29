#!/bin/zsh
# 用法：shoot.sh <App 路徑> <輸出資料夾>；在已開機的模擬器上截全套畫面（各狀態 × 平面／iOS 風格 × 淺色／深色）
set -u
APP=$1; OUT=$2; BUNDLE=com.example.dzdz
mkdir -p $OUT
xcrun simctl install booted "$APP"
xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
STATES=(idle composing partial expanded expanded-alternatives candidate-menu associated english press longpress
        symbols numeric history emoji emoji-variant settings settings-bottom)
shot(){ xcrun simctl launch --terminate-running-process booted $BUNDLE "$@" >/dev/null; sleep 3; }
for mode in light dark; do
  xcrun simctl ui booted appearance $mode
  for theme in flat ios; do
    i=1
    for st in $STATES; do
      shot -demo $st -themeStyle $theme
      xcrun simctl io booted screenshot "$OUT/鍵盤_$(printf %02d $i)_${st}_${theme}_${mode}.png" >/dev/null 2>&1
      i=$((i+1))
    done
  done
  shot; xcrun simctl io booted screenshot "$OUT/App_01_安裝說明_${mode}.png" >/dev/null 2>&1
  shot -guide licenses; xcrun simctl io booted screenshot "$OUT/App_02_資料來源與授權_${mode}.png" >/dev/null 2>&1
done
xcrun simctl ui booted appearance light
xcrun simctl status_bar booted clear
ls $OUT | wc -l
