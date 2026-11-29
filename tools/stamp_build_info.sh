#!/bin/sh
# Xcode Run Script：把編譯時間與 git commit 寫進產物的 Info.plist，供 ⚙︎ 面板顯示
PLIST="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
[ -f "$PLIST" ] || { echo "warning: 找不到 $PLIST，略過編譯資訊"; exit 0; }
TIME=$(date '+%Y-%m-%d %H:%M')
COMMIT=$(git -C "$SRCROOT" rev-parse --short HEAD 2>/dev/null || echo "unknown")
if [ -n "$(git -C "$SRCROOT" status --porcelain 2>/dev/null)" ]; then
  COMMIT="${COMMIT}＋未提交變更"
fi
for KEY in SmoothBuildTime SmoothBuildCommit; do
  /usr/libexec/PlistBuddy -c "Delete :$KEY" "$PLIST" >/dev/null 2>&1
done
/usr/libexec/PlistBuddy -c "Add :SmoothBuildTime string $TIME" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :SmoothBuildCommit string $COMMIT" "$PLIST"
