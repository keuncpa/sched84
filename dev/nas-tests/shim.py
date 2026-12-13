import sys, json; sys.path.insert(0,'/tmp/xlt')
from http.server import BaseHTTPRequestHandler, HTTPServer
from harness import TestApi
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])).decode()); name = self.path.rsplit('/', 1)[-1]; tok = body.pop('p_token')
        try: out = json.dumps(TestApi(tok).rpc(name, **body)).encode(); code = 200
        except Exception as e: out = json.dumps({'message': str(e)[-200:]}).encode(); code = 403 if 'bad token' in str(e) else 400
        self.send_response(code); self.send_header('Content-Type', 'application/json'); self.end_headers(); self.wfile.write(out)
    def log_message(self, *a): pass
HTTPServer(('127.0.0.1', 8899), H).serve_forever()
