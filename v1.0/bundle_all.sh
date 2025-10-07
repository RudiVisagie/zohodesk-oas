#!/usr/bin/env bash
# v3: robust logging & trace
set -Eeuo pipefail
shopt -s nullglob

OUT_DIR="_resolved"
LOG_DIR="_logs"
mkdir -p "$OUT_DIR" "$LOG_DIR/per-file"

# -------- logging pipeline (auto-fallback if stdbuf is missing) --------
use_stdbuf=1
if ! command -v stdbuf >/dev/null 2>&1; then
  use_stdbuf=0
fi

if [[ $use_stdbuf -eq 1 ]]; then
  exec > >(stdbuf -oL tee -a "$LOG_DIR/run.out.log") \
       2> >(stdbuf -eL tee -a "$LOG_DIR/run.err.log" >&2)
else
  echo "stdbuf not found; logging without line buffering" | tee -a "$LOG_DIR/run.out.log"
  exec > >(tee -a "$LOG_DIR/run.out.log") \
       2> >(tee -a "$LOG_DIR/run.err.log" >&2)
fi

# -------- bash trace to separate file --------
export PS4='+ [$(date "+%F %T")] ${BASH_SOURCE##*/}:${LINENO}: ${FUNCNAME[0]:-main}() '
exec 5>>"$LOG_DIR/trace.log"
export BASH_XTRACEFD=5
set -x

# -------- config --------
: "${NODE_OPTIONS:=--max-old-space-size=4096}"
export NODE_OPTIONS
REDECLI_BIN="${REDECLI_BIN:-redocly}"
if ! command -v "$REDECLI_BIN" >/dev/null 2>&1; then
  REDECLI_BIN="npx -y @redocly/cli@latest"
fi

# -------- system info --------
echo "Working dir: $(pwd)"
echo "Node: $(node -v)"
echo "Using CLI: $REDECLI_BIN"
echo "NODE_OPTIONS=$NODE_OPTIONS"
echo "Logs dir: $LOG_DIR  | Output dir: $OUT_DIR"
echo "Memory snapshot:"
free -h || true
echo "Disk snapshot for this dir:"
df -h . || true

# -------- file list --------
mapfile -t files < <(ls -1 *.json 2>/dev/null)
total=${#files[@]}
printf '%s\n' "${files[@]}" > "$LOG_DIR/filelist.txt"
echo "Found $total JSON files to dereference."

if (( total == 0 )); then
  echo "No *.json files found here. Are you in zohodesk-oas/v1.0 ?"
  exit 1
fi

# Preflight: verify Redocly is runnable and (optionally) bundle Common.json once
if [[ -f "Common.json" && ! -f "$OUT_DIR/Common.json" ]]; then
  echo "Preflight: checking Redocly on Common.json"
  $REDECLI_BIN --version
  $REDECLI_BIN bundle "Common.json" --dereferenced -o "$OUT_DIR/Common.json"
fi

# Track last file even if we crash
last_file=""
trap 'echo "Trapped exit (code=$?): last_file=${last_file}" >> "'"$LOG_DIR"'/run.err.log"' EXIT

failed=()
i=0
echo "BEGIN LOOP"
for f in "${files[@]}"; do
  ((++i))
  last_file="$f"
  out="$OUT_DIR/$f"
  flog="$LOG_DIR/per-file/${f%.json}.log"

  if [[ -f "$out" ]]; then
    echo "[$i/$total] ✔ Skipping $f (already done)"
    continue
  fi

  echo "[$i/$total] → Bundling $f (log: $flog)"
  if ! bash -lc "$REDECLI_BIN bundle \"$f\" --dereferenced -o \"$out\"" >"$flog" 2>&1; then
    echo "✖ Failed on $f (see $flog)"
    rm -f "$out" || true
    failed+=("$f")
    continue
  fi
done
trap - EXIT

echo
echo "=== Summary ==="
echo "Succeeded: $(( total - ${#failed[@]} )) / $total"
if ((${#failed[@]})); then
  printf '%s\n' "${failed[@]}" | tee "$LOG_DIR/failed.list"
  echo "Failed list saved to $LOG_DIR/failed.list"
  exit 3
fi
echo "All done. Resolved files are in $OUT_DIR"
