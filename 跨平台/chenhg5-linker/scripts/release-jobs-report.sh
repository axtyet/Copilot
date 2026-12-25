#!/usr/bin/env bash
# release-jobs-report.sh RUN_ID [--repo OWNER/NAME] [--skip JOB]
#
# Reports every job of a workflow run: result, how long it waited for a
# runner and how long it ran, the runner, and for a failed job the step
# that failed. It also says in plain words why a job did not finish,
# which matters most for the Mac app (macOS runners can queue for a long
# time):
#
#   never got a runner   cancelled (or timed out) while still queued
#   timed out            it ran until its timeout-minutes
#   failed at <step>     a step failed
#
# Uses the REST API through `gh api`. Writes Markdown to
# $GITHUB_STEP_SUMMARY when set, and to the terminal. It only reports:
# the exit status is 0 unless the run cannot be read.
set -u

RUN=${1:-}
case "$RUN" in [0-9]*) ;; *) echo "usage: $0 RUN_ID [--repo OWNER/NAME] [--skip JOB]" >&2; exit 2 ;; esac
shift
REPO=${GITHUB_REPOSITORY:-} SKIP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO=$2; shift 2 ;;
    --skip) SKIP=$2; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
if [ -z "$REPO" ]; then
  REPO=$(git remote get-url origin 2>/dev/null | sed -E 's#^.*github\.com[:/]##; s#\.git$##; s#^.*/git/##')
fi

# One line per job, | separated: name, status, conclusion, minutes queued,
# minutes run, runner, failed step, diagnosis. Times are whole minutes. A
# job with no runner and no steps never started: all its time was queue.
# A job reused from an earlier attempt of the run started before this
# attempt was created: its queue time is "-".
# The job to leave out (the reporting job itself), as a JSON string.
skipjson=$(printf '%s' "$SKIP" | sed 's/\\/\\\\/g; s/"/\\"/g')
# shellcheck disable=SC2016 # $step, $why ... are jq variables
JQ='def skip: "'"$skipjson"'";
def mins(a; b): if a == null or b == null then "-" else (((b | fromdateiso8601) - (a | fromdateiso8601)) / 60 | floor | tostring) end;
.jobs[]
| select(.name != skip)
| (.steps // [] | map(select(.conclusion == "failure")) | first | .name // "") as $step
| (.runner_name // "") as $runner
| ($runner == "" and (.steps // [] | length) == 0) as $norunner
| (if .started_at != null and .created_at != null and (.started_at | fromdateiso8601) < (.created_at | fromdateiso8601) then true else false end) as $earlier
| (if $norunner then mins(.created_at; .completed_at) elif $earlier then "-" else mins(.created_at; .started_at) end) as $queued
| (if $norunner then "-" else mins(.started_at; .completed_at) end) as $ran
| (if .status != "completed" then "still " + .status
   elif .conclusion == "success" then (if $earlier then "ok (from an earlier attempt)" else "ok" end)
   elif .conclusion == "skipped" then "skipped (a job it needs did not succeed)"
   elif $norunner then "never got a runner: " + .conclusion + " after waiting " + $queued + " min in the queue"
   elif .conclusion == "timed_out" or (.conclusion == "cancelled" and ($step == ""))
     then .conclusion + " after running " + $ran + " min (timeout-minutes, or cancelled by hand)"
   elif $step != "" then "failed at step: " + $step
   else .conclusion end) as $why
| [.name, .status, (.conclusion // "-"), $queued, $ran, (if $runner == "" then "-" else $runner end), $step, $why]
| map(gsub("\\|"; "/")) | join("|")
'
lines=$(gh api "repos/$REPO/actions/runs/$RUN/jobs?per_page=100" --jq "$JQ") || {
  echo "cannot read the jobs of run $RUN in $REPO" >&2
  exit 1
}

{
  echo "### Jobs of run $RUN"
  echo
  echo "| Job | Result | Queued (min) | Ran (min) | Runner | Why |"
  echo "|---|---|---|---|---|---|"
  printf '%s\n' "$lines" | while IFS="|" read -r name _ concl queued ran runner _ why; do
    [ -z "$name" ] && continue
    echo "| $name | $concl | $queued | $ran | $runner | $why |"
  done
  mac=$(printf '%s\n' "$lines" | awk -F'|' '$1 ~ /^mac-app/ {print $8; exit}')
  if [ -n "$mac" ] && [ "$mac" != ok ]; then
    echo
    echo "**mac-app: $mac.**"
    case "$mac" in
      "never got a runner"*) echo "No macOS runner picked the job up before it was cancelled or timed out. Nothing was built; re-run the failed jobs later (\`gh run rerun $RUN --failed\`, or Re-run failed jobs in the Actions page)." ;;
      *timeout*) echo "It started but did not finish within its timeout. Look at the last step that ran (signing and notarization wait on Apple)." ;;
      "failed at step"*) echo "Open that step's log in the run." ;;
    esac
  fi
} > "${TMPDIR:-/tmp}/release-jobs-$RUN.md"
cat "${TMPDIR:-/tmp}/release-jobs-$RUN.md"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "${TMPDIR:-/tmp}/release-jobs-$RUN.md" >> "$GITHUB_STEP_SUMMARY"
rm -f "${TMPDIR:-/tmp}/release-jobs-$RUN.md"
exit 0
