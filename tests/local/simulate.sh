#!/bin/sh
# Sends fake readings to a telemetry sink, so the whole path (ingest, store, Grafana,
# stale-source alerts) can be tried on one machine. See docs/RUNBOOKS.md, "Test the
# telemetry path locally". Not for production data.
#
#   tests/local/simulate.sh --url http://<ingest>:8427 --token-file /etc/homelab/secrets/telemetry/site-a.token \
#       --site site-a [--sources 3] [--interval 30] [--silent-after 300] [--once]
#
# Sources are sensor1..N on node n1 of the site. With --silent-after S the last source stops
# S seconds after the start while the others go on: the stale-source alert should name it.
set -eu

url=""; token=""; token_file=""; site="sim"; sources=3; interval=30; silent_after=0; once=0
usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --url) url=$2; shift 2 ;;
    --token) token=$2; shift 2 ;;
    --token-file) token_file=$2; shift 2 ;;
    --site) site=$2; shift 2 ;;
    --sources) sources=$2; shift 2 ;;
    --interval) interval=$2; shift 2 ;;
    --silent-after) silent_after=$2; shift 2 ;;
    --once) once=1; shift ;;
    -h|--help) usage 0 ;;
    *) echo "unknown option: $1" >&2; usage ;;
  esac
done

[ -n "$url" ] || { echo "--url is required" >&2; usage; }
if [ -z "$token" ] && [ -n "$token_file" ]; then token=$(cat "$token_file"); fi
[ -n "$token" ] || { echo "--token or --token-file is required" >&2; usage; }
case "$site$sources$interval$silent_after" in
  *[!a-z0-9-]*) echo "site must be [a-z0-9-]; the numbers must be digits" >&2; exit 2 ;;
esac

start=$(date +%s)
echo "sending $sources sources to $url as site=$site every ${interval}s (Ctrl-C to stop)"
while :; do
  now=$(date +%s)
  elapsed=$((now - start))
  body=""
  i=1
  while [ "$i" -le "$sources" ]; do
    if [ "$silent_after" -gt 0 ] && [ "$i" -eq "$sources" ] && [ "$elapsed" -ge "$silent_after" ]; then
      i=$((i + 1)); continue
    fi
    # A slow wave per source, in whole numbers (portable shell arithmetic).
    value=$(( 20 + (elapsed / 10 + i * 7) % 10 ))
    body="${body}sim_temperature,site=${site},node=n1,source=sensor${i} value=${value} ${now}000000000
"
    i=$((i + 1))
  done
  if [ -n "$body" ]; then
    code=$(printf '%s' "$body" | curl -s -o /dev/null -w '%{http_code}' -X POST \
      -H "Authorization: Bearer $token" --data-binary @- "$url/write" || true)
    echo "$(date +%T) sent, HTTP $code"
    [ "$code" = 204 ] || echo "expected 204: check the URL, the token and the site name" >&2
  else
    echo "$(date +%T) nothing to send"
  fi
  [ "$once" -eq 1 ] && break
  sleep "$interval"
done
