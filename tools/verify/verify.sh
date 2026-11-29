#!/bin/zsh
# 行為不變驗證：跑單元測試、選字／英文評測、觸控重播、nextword、延遲 3 次、iOS 編譯，與 baseline.sh 建立的基準逐筆比對。
# 用法：tools/verify/verify.sh <名稱>   （約 15 分鐘；結果在 $VERIFY_BASE/runs/<名稱>/compare.txt）
set -u
source "$(dirname "$0")/common.sh"
LABEL=$1
OUT=$BASE/runs/$LABEL
mkdir -p $OUT; cd $PKG
log(){ echo "[$(date +%H:%M:%S)] $*" | tee -a $OUT/progress.log; }
{ echo "HEAD $(git rev-parse HEAD)"; git diff --stat; } > $OUT/meta.txt
log "unit"; swift test > $OUT/unit.log 2>&1; echo "exit $?" >> $OUT/unit.log
log "eval"; swift test $REL --filter SmoothInputCoreTests.EvaluationTests > $OUT/eval.log 2>&1; cp $REPO/eval/reports/latest.json $OUT/eval_latest.json
log "english"; swift test $REL --filter SmoothInputCoreTests.EnglishEvaluationTests > $OUT/english.log 2>&1; cp $REPO/eval/reports/english_latest.json $OUT/english_latest.json
if [[ -f $TOUCH_INPUT ]]; then
  log "touch"; TOUCH_REPLAY_FILE=$TOUCH_INPUT TOUCH_REPLAY_DUMP=$OUT/touch_dump.tsv TOUCH_REPLAY_REPORT=$OUT/touch_report.txt \
    swift test $REL --filter TouchReplayTests > $OUT/touch.log 2>&1
fi
log "nextword"; (cd $REPO && python3 -I tools/nextword_eval.py --no-logs) > $OUT/nextword.log 2>&1
if [[ -f $TOUCH_INPUT ]]; then
  for r in 1 2 3; do log "latency $r"; EVAL_SERIAL=1 LATENCY_REPLAY_FILE=$TOUCH_INPUT swift test $REL --filter LatencyProfileTests > $OUT/latency_$r.log 2>&1; done
fi
log "ios build"; cd $REPO
for s in SmoothInput SmoothKeyboardExtension; do
  xcodebuild -project SmoothInput.xcodeproj -scheme $s -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO > $OUT/ios_$s.log 2>&1
  echo "exit $?" >> $OUT/ios_$s.log
done
log "compare"; python3 -I $REPO/tools/verify/compare.py --base $BASE $OUT | tee $OUT/compare.txt
log "done"
