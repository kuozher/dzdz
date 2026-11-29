# verify／baseline 共用設定（由兩個腳本 source）
REPO=$(cd "$(dirname "$0")/../.." && pwd)
PKG=$REPO/Packages/SmoothInputCore
DATA=${SMOOTH_DATA:-$HOME/SmoothInputData}
BASE=${VERIFY_BASE:-$DATA/refactor-baseline}
REL=(-c release -Xswiftc -enable-testing)
# 觸控重播／延遲用基準建立當下的固定副本（$BASE/inputs），之後貼新紀錄重產 touch_replay.tsv 也不影響比對
TOUCH_INPUT=$BASE/inputs/touch_replay.tsv
