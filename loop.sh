#!/usr/bin/env bash
# Polls every STEP seconds for DURATION seconds; publishes to data/ every FLUSH seconds.
set -u
STEP=${STEP:-300}; DURATION=${DURATION:-20400}; FLUSH=${FLUSH:-3600}
export MYRADL_DIR=${MYRADL_DIR:-$PWD/work}
mkdir -p "$MYRADL_DIR"
start=$(date +%s); last=$start

publish() {
  t=$(date -u +%H%M%S)
  for d in station_status bike_events bike_full; do
    mkdir -p data/$d
    for f in "$MYRADL_DIR/$d"/*.csv; do
      [ -s "$f" ] || continue
      gzip -9nc "$f" > "data/$d/$(basename "$f" .csv)_$t.csv.gz"
      # an empty bike_full file tells the collector that today's copy exists
      if [ $d = bike_full ]; then : > "$f"; else rm "$f"; fi
    done
  done
  if [ -s "$MYRADL_DIR/runs.csv" ]; then
    mkdir -p data/runs; mv "$MYRADL_DIR/runs.csv" "data/runs/$(date -u +%F)_$t.csv"
  fi
  for f in "$MYRADL_DIR"/daily_raw/*/*.json; do
    [ -e "$f" ] || continue
    o="data/daily_raw/$(basename "$(dirname "$f")")/$(basename "$f").gz"
    [ -e "$o" ] || { mkdir -p "$(dirname "$o")"; gzip -9nc "$f" > "$o"; }
  done
  git add data
  git diff --cached --quiet || git commit -qm "data $(date -u +%FT%TZ)"
  for i in 1 2 3; do git pull -q --rebase && git push -q && return; sleep 10; done
  echo "push failed; will retry at the next publish"
}

while :; do
  Rscript collect_myradl.R
  now=$(date +%s)
  if [ $((now - last)) -ge "$FLUSH" ]; then publish; last=$now; fi
  now=$(date +%s)
  [ $((now - start + STEP)) -ge "$DURATION" ] && break
  sleep $((STEP - now % STEP))   # stay aligned to :00, :05, :10...
done
publish
