#!/usr/bin/env python3
"""Deterministic two-writer race using actual upload/merge and offline HTTP mocks."""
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
substore_api() { printf official; }
sub_report_dir() { printf '%s' "$TMP"; }
substore_links_file() { printf '%s/local' "$TMP"; }
sub_load_http_timeouts() { :; }
substore_token() { :; }
url_encode() { printf '%s' "$1"; }
sub_content_hash() { sha256sum "$1" | awk '{print $1}'; }
substore_official_target() { printf sing-box; }
sub_url_file() { printf '%s/url' "$TMP"; }
set_setting() { :; }
SUB_REQUEST_TIMEOUT_EXPLICIT=''; SUB_CONNECT_TIMEOUT_EXPLICIT=''
wait_marker() {
  local count=0
  while [ ! -f "$1" ]; do
    count=$((count+1)); [ "$count" -lt 500 ] || return 1
    sleep 0.01
  done
}
sub_http() {
  local method="$1" response="$4"
  printf '%s %s\n' "$WRITER" "$method" >>"$SHARED/http.log"
  if [ "$method" = GET ]; then
    if [ ! -f "$TMP/initial-read" ]; then
      cp "$SHARED/state.json" "$response" || return 1
      touch "$TMP/initial-read" "$SHARED/read-$WRITER"
      wait_marker "$SHARED/read-A" && wait_marker "$SHARED/read-B" || return 1
    else
      cp "$SHARED/state.json" "$response" || return 1
      touch "$SHARED/verified-$WRITER"
    fi
  elif [ "$method" = PATCH ]; then
    if [ "$WRITER" = B ]; then wait_marker "$SHARED/verified-A" || return 1; fi
    cp -- "$5" "$SHARED/state.json" || return 1
    cp -- "$SHARED/state.json" "$response" || return 1
  else return 1; fi
  printf 200
}
sub_report_substore_upload shared 1
'''
results=[]
for variant,root in [('candidate',SOURCE)]:
    with tempfile.TemporaryDirectory(prefix='mm-offline-race-') as d:
        shared=Path(d)
        (shared/'state.json').write_text(json.dumps({'name':'shared','source':'local','content':'vless://old@203.0.113.1:443?type=tcp#Old\n'}))
        procs={}
        for writer,ip in [('A','2'),('B','3')]:
            p=shared/writer; p.mkdir()
            (p/'local').write_text(f'vless://{writer.lower()}@203.0.113.{ip}:443?type=tcp#{writer}\n')
            env=os.environ.copy(); env.update(REPO=str(root),TMP=str(p),SHARED=d,WRITER=writer,
               http_proxy='http://127.0.0.1:9',https_proxy='http://127.0.0.1:9')
            procs[writer]=subprocess.Popen(['bash','-c',SCRIPT],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
        row={'variant':variant,'writers':{}}
        for writer,proc in procs.items():
            output,_=proc.communicate(timeout=15)
            row['writers'][writer]={'rc':proc.returncode,'output':output}
        final=json.loads((shared/'state.json').read_text())['content']
        row['final_content']=final
        row['a_node_present']='203.0.113.2' in final
        row['b_node_present']='203.0.113.3' in final
        row['both_reported_success']=all(r['rc']==0 for r in row['writers'].values())
        row['http_log']=(shared/'http.log').read_text() if (shared/'http.log').exists() else ''
        results.append(row)
        print(json.dumps(row,ensure_ascii=False),flush=True)
assert not results[0]['both_reported_success'] and not results[0]['http_log']
