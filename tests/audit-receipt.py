#!/usr/bin/env python3
"""Inject failures into the real receipt helper, including an if-call context."""
from pathlib import Path
import json, os, subprocess, tempfile
HERE=Path(__file__).resolve().parent
SOURCE=HERE.parent
COMMON=r'''
set -eEuo pipefail
source "$REPO/lib/argo.sh"
cloudflared_pin_cache_file() { builtin printf '%s/cache' "$TMP"; }
DIGEST="$(builtin printf '%064d' 0)"
'''
CASES={
 'receipt_write_failure_rejected_and_old_cache_preserved':r'''
builtin printf 'OLD CACHE\n' >"$TMP/cache"
printf() { case "$1" in 'digest '*) return 42 ;; *) builtin printf "$@" ;; esac; }
if cloudflared_record_digest 2026.12.1 amd64 "$DIGEST"; then exit 1; fi
grep -qx 'OLD CACHE' "$TMP/cache"
''',
 'receipt_publish_failure_cleans_staging_file':r'''
mktemp() {
  local x
  x="$(command mktemp "$@")" || return 1
  builtin printf '%s' "$x" >"$TMP/cache-temp"
  builtin printf '%s' "$x"
}
mv() { return 42; }
if cloudflared_record_digest 2026.12.1 amd64 "$DIGEST"; then exit 1; fi
[ ! -e "$(cat "$TMP/cache-temp")" ]
''',
 'receipt_success_preserves_other_arch_and_version':r'''
builtin printf 'digest 2026.12.1 arm64 A\ndigest 2026.12.0 amd64 B\ndigest 2026.12.1 amd64 OLD\n' >"$TMP/cache"
cloudflared_record_digest 2026.12.1 amd64 "$DIGEST" || exit 1
grep -qx 'digest 2026.12.1 arm64 A' "$TMP/cache" &&
grep -qx 'digest 2026.12.0 amd64 B' "$TMP/cache" &&
grep -qx "digest 2026.12.1 amd64 $DIGEST" "$TMP/cache" &&
! grep -q OLD "$TMP/cache"
'''
}
results=[]
for variant,root in [('candidate',SOURCE)]:
    for name,body in CASES.items():
        with tempfile.TemporaryDirectory(prefix='mm-receipt-') as d:
            env=os.environ.copy();env.update(REPO=str(root),TMP=d)
            run=subprocess.run(['bash','-c',COMMON+body],env=env,capture_output=True,text=True,timeout=15)
            row={'variant':variant,'case':name,'desired_behavior':run.returncode==0,'rc':run.returncode,'output':run.stdout+run.stderr}
            results.append(row)
            print(json.dumps(row,ensure_ascii=False))
            tracked=Path(d)/'cache-temp'
            if tracked.exists():
                staging=Path(tracked.read_text())
                if staging.parent==Path('/tmp') and staging.name.startswith('tmp.'):
                    staging.unlink(missing_ok=True)
assert all(r['desired_behavior'] for r in results if r['variant']=='candidate')
