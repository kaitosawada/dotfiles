# Show Forgejo Actions job logs from the CLI.
#
# Forgejo 16+ exposes the logs through the API; fj (forgejo-cli) 0.7.0 does not
# have a logs subcommand yet, so this talks to the API directly with the same
# token that fj stores.
#
# usage: fj-logs [options] <run> [job]
#   <run>   run number shown in the web UI (or the internal run id)
#   [job]   job index in the run, or a (unique part of a) job name
#
# options:
#   -l, --list          list the jobs of the run (default when [job] is omitted)
#       --failed        print the logs of all failed jobs
#       --zip           download all job logs of the run as a zip
#       --out <file>    output file for --zip (default: run-<run>-logs.zip)
#   -R, --repo <repo>   owner/repo (default: parsed from the origin remote)
#   -H, --host <host>   Forgejo host (default: from the remote, else the fj host)
#   -h, --help          show this help
#
# environment:
#   FORGEJO_TOKEN       API token (default: fj's token store for the host)

set -uo pipefail

usage() {
  sed -n '3,25p' "$0" | sed -E 's/^# ?//'
}

die() {
  echo "fj-logs: $*" >&2
  exit 1
}

host=""
repo=""
list=0
failed=0
zip=0
out=""

positionals=()
while [ $# -gt 0 ]; do
  case "$1" in
    -l | --list)
      list=1
      shift
      ;;
    --failed)
      failed=1
      shift
      ;;
    --zip)
      zip=1
      shift
      ;;
    --out)
      [ $# -ge 2 ] || die "--out requires a file name"
      out=$2
      shift 2
      ;;
    -R | --repo)
      [ $# -ge 2 ] || die "$1 requires owner/repo"
      repo=$2
      shift 2
      ;;
    -H | --host)
      [ $# -ge 2 ] || die "$1 requires a host"
      host=$2
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    --)
      shift
      positionals+=("$@")
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      positionals+=("$1")
      shift
      ;;
  esac
done

[ ${#positionals[@]} -ge 1 ] || {
  usage >&2
  exit 1
}
run_arg=${positionals[0]}
job_arg=${positionals[1]:-}

case "$run_arg" in
  '' | *[!0-9]*) die "run は数字で指定してください: $run_arg" ;;
esac

url=$(git remote get-url origin 2>/dev/null || true)
if [ -z "$host" ] && [ -n "$url" ]; then
  # git@host:owner/repo.git | ssh://git@host/owner/repo.git | https://host/owner/repo.git
  host=$(printf '%s' "$url" | sed -E 's#^[a-zA-Z+]+://##; s#^[^@/]+@##; s#^([^/:]+).*#\1#')
fi
if [ -z "$repo" ] && [ -n "$url" ]; then
  repo=$(printf '%s' "$url" | sed -E 's#^[a-zA-Z+]+://[^/]+/##; s#^[^@]+@[^:]+:##; s#\.git$##; s#/+$##')
fi
if [ -z "$host" ] && [ -r "$HOME/.local/share/forgejo-cli/keys.json" ]; then
  host=$(jq -r '.hosts | keys[0] // empty' "$HOME/.local/share/forgejo-cli/keys.json")
fi
[ -n "$host" ] || die "no host; pass -H <host>"
[ -n "$repo" ] || die "no repo; pass -R owner/repo"

base="https://$host/api/v1/repos/$repo"

token=${FORGEJO_TOKEN:-}
if [ -z "$token" ] && [ -r "$HOME/.local/share/forgejo-cli/keys.json" ]; then
  token=$(jq -r --arg h "$host" '.hosts[$h].token // empty' "$HOME/.local/share/forgejo-cli/keys.json")
fi
# The sops secret is the token seeded into fj for git.ozonehl.dev. Do not send
# it to an arbitrary host passed with -H.
if [ -z "$token" ] && [ "$host" = "git.ozonehl.dev" ] &&
  [ -r "$HOME/.config/sops-nix/secrets/forgejo-token" ]; then
  token=$(cat "$HOME/.config/sops-nix/secrets/forgejo-token")
fi

api() {
  if [ -n "$token" ]; then
    curl -fsS --max-time 30 -H "Authorization: token $token" "$@"
  else
    curl -fsS --max-time 30 "$@"
  fi
}

version=$(api "https://$host/api/v1/version" | jq -r '.version // empty') ||
  die "$host の API に接続できません"
major=${version%%.*}
case "$major" in
  '' | *[!0-9]*) die "Forgejo のバージョンを判定できません: ${version:-unknown}" ;;
esac
if [ "$major" -lt 16 ]; then
  die "Forgejo $version には Actions ログ API がありません（16 以降で追加）。サーバーのアップグレードが必要です。"
fi

# Map the UI run number (index_in_repo) to the internal run id.
find_run() {
  local want=$1 page=1 body id index total
  while :; do
    body=$(api "$base/actions/runs?limit=50&page=$page") || return 1
    id=$(printf '%s' "$body" | jq -r --argjson n "$want" '
      .workflow_runs[] | select(.index_in_repo == $n) | .id' | head -n 1)
    [ -n "$id" ] && {
      printf '%s\n' "$id"
      return 0
    }
    total=$(printf '%s' "$body" | jq -r '.total_count // 0')
    index=$((page * 50))
    [ "$index" -lt "$total" ] || break
    page=$((page + 1))
    [ "$page" -le 40 ] || break
  done

  # Maybe the caller passed the internal run id directly.
  if api "$base/actions/runs/$want" >/dev/null 2>&1; then
    printf '%s\n' "$want"
    return 0
  fi
  return 1
}

run_id=$(find_run "$run_arg") || die "run '$run_arg' が見つかりません"

if [ "$zip" = 1 ]; then
  out=${out:-run-$run_arg-logs.zip}
  api "$base/actions/runs/$run_id/logs" -o "$out" || die "ログの zip を取得できません"
  echo "$out"
  exit 0
fi

jobs=$(api "$base/actions/runs/$run_id/jobs") || die "run $run_id のジョブを取得できません"

print_jobs() {
  printf '%s' "$jobs" | jq -r '
    to_entries[] |
    "\(.key)\t\(.value.name)\t\(.value.status)\tid=\(.value.id)"' |
    awk -F'\t' '{
      printf "%-3s %-10s %s (%s)\n", $1, $2, $3, $4
    }'
}

if [ -z "$job_arg" ] && [ "$failed" = 0 ] && [ "$list" = 0 ]; then
  list=1
fi

select_job() {
  local spec=$1
  local by_index by_name
  by_index=$(printf '%s' "$jobs" | jq -r --arg s "$spec" '
    to_entries[] | select((.key | tostring) == $s) | .value.id' | head -n 1)
  if [ -n "$by_index" ]; then
    printf '%s\n' "$by_index"
    return 0
  fi
  by_name=$(printf '%s' "$jobs" | jq -r --arg s "$spec" '
    [to_entries[] | select(.value.name | contains($s))] |
    if length == 1 then .[0].value.id else empty end' | head -n 1)
  if [ -n "$by_name" ]; then
    printf '%s\n' "$by_name"
    return 0
  fi
  return 1
}

print_log() {
  local id=$1 attempt rc err
  attempt=$(printf '%s' "$jobs" | jq -r --argjson id "$id" '
    .[] | select(.id == $id) | .attempt // 1' | head -n 1)
  err=$(mktemp)
  api "$base/actions/jobs/$id/logs?attempt=$attempt" 2>"$err"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$err"
    return 0
  fi
  # 23: the reader (head/less) closed the pipe. Nothing is wrong.
  if [ "$rc" -eq 23 ]; then
    rm -f "$err"
    return 0
  fi
  cat "$err" >&2
  rm -f "$err"
  echo "fj-logs: job $id のログはありません（skipped か保存期限切れ）" >&2
  return 1
}

if [ "$list" = 1 ]; then
  print_jobs
  exit 0
fi

if [ "$failed" = 1 ]; then
  ids=$(printf '%s' "$jobs" | jq -r '
    .[] | select(.status == "failure" or .status == "error" or .status == "timed_out") | .id')
  [ -n "$ids" ] || die "失敗したジョブはありません"
  rc=0
  for id in $ids; do
    print_log "$id" || rc=1
    printf '\n'
  done
  exit "$rc"
fi

id=$(select_job "$job_arg") ||
  die "job '$job_arg' が見つかりません（fj-logs -l $run_arg で一覧）"
print_log "$id"
