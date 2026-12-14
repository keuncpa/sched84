import sys, json, subprocess, os, time, datetime
sys.path.insert(0, '/home/claude/repo/nas'); sys.path.insert(0, '/home/claude/repo/nas/vendor')
import main
PSQL = "/usr/lib/postgresql/16/bin/psql -h /tmp -p 5544 -d t3 -At -v ON_ERROR_STOP=1"
def sql(q, role=None, sub=None):
    pre = ''
    if role: pre += "set role %s; " % role
    if sub: pre += "select set_config('request.jwt.claim.sub','%s', false); " % sub
    open('/tmp/xlt/q.sql', 'w', encoding='utf-8').write(pre + q + ';\n'); os.chmod('/tmp/xlt/q.sql', 0o644)
    r = subprocess.run(['su', 'postgres', '-c', PSQL + ' -f /tmp/xlt/q.sql'], capture_output=True, text=True, cwd='/tmp')
    if r.returncode: raise RuntimeError(r.stderr[-600:])
    return [l for l in r.stdout.split('\n') if l and l not in ('SET',)]
class TestApi:
    def __init__(self, token): self.token = token
    def notify(self): return dict(people=len(self.rpc('xl_notify_take')), devices=0, sent=0)   # 실제 발송은 하지 않음
    def rpc(self, name, **args):
        a = dict(args, p_token=self.token)
        parts = ', '.join("%s => $j$%s$j$%s" % (k, v if isinstance(v, str) else json.dumps(v, ensure_ascii=False), '' if isinstance(v, str) else '::jsonb') for k, v in a.items())
        out = sql("select public.%s(%s)" % (name, parts), role='anon')
        return json.loads(out[-1])
