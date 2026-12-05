#!/usr/bin/env python3
"""Check the ordinary single-writer upload path survives the reference changes."""
from pathlib import Path
import json, os, subprocess, tempfile
HERE=Path(__file__).resolve().parent
SOURCE=HERE.parent
SCRIPT=r'''
source "$REPO/lib/sub-report.sh"
print_err() { printf '%s\n' "$*" >&2; }
print_warn() { printf '%s\n' "$*" >&2; }
print_ok() { printf '%s\n' "$*"; }
command_exists() { command -v "$1" >/dev/null 2>&1; }
substore_base() { printf https://offline.invalid; }
substore_api() { printf '%s' "$API"; }
sub_report_dir() { printf '%s' "$TMP"; }
substore_links_file() { printf '%s/local' "$TMP"; }
sub_load_http_timeouts() { :; }
substore_token() { :; }
url_encode() { printf '%s' "$1"; }
sub_content_hash() { sha256sum "$1" | awk '{print $1}'; }
substore_official_target() { printf sing-box; }
substore_native_target() { printf mihomo; }
sub_url_file() { printf '%s/url' "$TMP"; }
set_setting() { :; }
SUB_REQUEST_TIMEOUT_EXPLICIT=''; SUB_CONNECT_TIMEOUT_EXPLICIT=''
sub_http() {
  local method="$1" url="$2" response="$4"
  if [[ "$url" == *'/api/link/source/'* ]]; then
    printf '%s\n' '{"status":"success","data":{"url":"https://offline.invalid/download/fixture"}}' >"$response"
  else
    if [ "$method" = PATCH ]; then
      jq --slurpfile payload "$5" '.content=$payload[0].content' "$TMP/state.json" >"$TMP/staging.json" || return 1
      mv -- "$TMP/staging.json" "$TMP/state.json" || return 1
    elif [ "$method" != GET ]; then return 1; fi
    if [ "$API" = native ]; then
      jq '{status:"success",data:.}' "$TMP/state.json" >"$response" || return 1
    else cp -- "$TMP/state.json" "$response" || return 1; fi
  fi
  printf 200
}
if [ "$API" = native ]; then
  sub_report_substore_native_upload fixture 0 || exit 1
else sub_report_substore_upload fixture 0 || exit 1; fi
previous="$(substore_last_uploaded_file fixture)" || exit 1
cmp -s "$TMP/local" "$previous" || exit 1
jq -e '.content | contains("203.0.113.2") and contains("203.0.113.1")' "$TMP/state.json" >/dev/null || exit 1
printf 'snapshot=%s\n' "$previous"
'''
results=[]
for variant,root in [('candidate',SOURCE)]:
    for api in ['official','native']:
        with tempfile.TemporaryDirectory(prefix='mm-single-upload-') as d:
            p=Path(d)
            (p/'state.json').write_text(json.dumps({'name':'fixture','source':'local','content':'vless://old@203.0.113.1:443?type=tcp#Old\n'}))
            (p/'local').write_text('vless://new@203.0.113.2:443?type=tcp#New\n')
            env=os.environ.copy(); env.update(REPO=str(root),TMP=d,API=api)
            run=subprocess.run(['bash','-c',SCRIPT],env=env,capture_output=True,text=True,timeout=15)
            row={'variant':variant,'api':api,'rc':run.returncode,'output':run.stdout+run.stderr}
            results.append(row)
            print(json.dumps(row,ensure_ascii=False))
assert all(r['rc']==0 for r in results)
