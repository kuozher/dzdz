#!/bin/zsh
# 建立「行為不變驗證」的基準；之後用 verify.sh <名稱> 比對。刻意改變行為（評測、觸控重播結果變了）後要重建。
# 用法：tools/verify/baseline.sh            （約 40 分鐘）
#   SMOOTH_DATA：個人資料目錄（預設 ~/SmoothInputData，需有 touch_replay.tsv；沒有時觸控重播與延遲略過）
#   VERIFY_BASE：基準輸出目錄（預設 $SMOOTH_DATA/refactor-baseline）；舊基準的檔案移到 old-<時間>/
set -u
source "$(dirname "$0")/common.sh"
mkdir -p $BASE
if [[ -f $BASE/meta.txt ]]; then
  OLD=$BASE/old-$(date +%Y%m%d-%H%M)
  mkdir -p $OLD
  for f in $BASE/*(.N) $BASE/inputs(N); do mv $f $OLD/; done
fi
mkdir -p $BASE/inputs
[[ -f $DATA/touch_replay.tsv ]] && cp $DATA/touch_replay.tsv $TOUCH_INPUT
cd $PKG
{ echo "HEAD $(git rev-parse HEAD)"; echo "建立 $(date '+%Y-%m-%d %H:%M')"; git status --short; } > $BASE/meta.txt
log(){ echo "[$(date +%H:%M:%S)] $*" | tee -a $BASE/progress.log; }

log "unit tests"
swift test > $BASE/unit.log 2>&1; echo "exit $?" >> $BASE/unit.log
for run in 1 2; do
  log "eval run $run"
  swift test $REL --filter SmoothInputCoreTests.EvaluationTests > $BASE/eval_$run.log 2>&1
  cp $REPO/eval/reports/latest.json $BASE/eval_latest_$run.json
  log "english eval run $run"
  swift test $REL --filter SmoothInputCoreTests.EnglishEvaluationTests > $BASE/english_$run.log 2>&1
  cp $REPO/eval/reports/english_latest.json $BASE/english_latest_$run.json
  if [[ -f $TOUCH_INPUT ]]; then
    log "touch replay run $run"
    TOUCH_REPLAY_FILE=$TOUCH_INPUT TOUCH_REPLAY_DUMP=$BASE/touch_dump_$run.tsv TOUCH_REPLAY_REPORT=$BASE/touch_report_$run.txt \
      swift test $REL --filter TouchReplayTests > $BASE/touch_$run.log 2>&1
  fi
done
log "nextword eval"
(cd $REPO && python3 -I tools/nextword_eval.py --no-logs) > $BASE/nextword.log 2>&1
if [[ -f $TOUCH_INPUT ]]; then
  for run in 1 2 3 4 5; do
    log "latency run $run"
    EVAL_SERIAL=1 LATENCY_REPLAY_FILE=$TOUCH_INPUT swift test $REL --filter LatencyProfileTests > $BASE/latency_$run.log 2>&1
  done
fi
log "stability / thresholds"
python3 -I $REPO/tools/verify/compare.py --baseline $BASE | tee $BASE/baseline_check.txt
log "done"
