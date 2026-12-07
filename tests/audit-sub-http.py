#!/usr/bin/env python3
"""Exercise reporting HTTP isolation against curl user configuration, on loopback."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os
import subprocess
import tempfile
import threading

root = Path(__file__).resolve().parent.parent
requests = []

class Handler(BaseHTTPRequestHandler):
    def handle_request(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', '0')))
        requests.append((self.command, body, self.headers.get('X-Injected')))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"status":"success"}')
    do_GET = handle_request
    do_POST = handle_request
    do_PATCH = handle_request
    def log_message(self, *_):
        pass

server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
worker = threading.Thread(target=server.serve_forever, daemon=True)
worker.start()
try:
    with tempfile.TemporaryDirectory(prefix='mm-report-http-') as temporary:
        scratch = Path(temporary)
        (scratch / '.curlrc').write_text('request = DELETE\nheader = "X-Injected: yes"\n')
        (scratch / 'headers').write_text('Content-Type: application/json\n')
        (scratch / 'payload').write_bytes(b'{"content":"fixture"}\n')
        env = dict(os.environ, REPO=str(root), CURL_HOME=temporary, SCRATCH=temporary,
                   URL=f'http://127.0.0.1:{server.server_port}/api/source', NO_PROXY='127.0.0.1')
        script = r'''
set -euo pipefail
source "$REPO/lib/sub-report.sh"
for method in GET POST PATCH; do
  status="$(sub_http "$method" "$URL" "$SCRATCH/headers" "$SCRATCH/response" "$SCRATCH/payload")"
  [ "$status" = 200 ]
done
if sub_http GET "file://$SCRATCH/payload" "$SCRATCH/headers" "$SCRATCH/forbidden"; then exit 1; fi
[ ! -s "$SCRATCH/forbidden" ]
'''
        subprocess.run(['bash', '-c', script], env=env, check=True, timeout=15, capture_output=True)
        assert [entry[0] for entry in requests] == ['GET', 'POST', 'PATCH'], requests
        print('ok 1 - curl configuration cannot change reporting request methods')
        assert all(entry[2] is None for entry in requests), requests
        assert [entry[1] for entry in requests] == [b'', (scratch/'payload').read_bytes(), (scratch/'payload').read_bytes()]
        print('ok 2 - request headers and exact payload bytes remain manager controlled')
        print('ok 3 - reporting refuses non-HTTP protocols without reading local content')
finally:
    server.shutdown()
    server.server_close()
    worker.join()
print('PASS: 3 reporting HTTP assertions')
