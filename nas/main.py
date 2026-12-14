#!/usr/bin/env python3
"""84부 일정표: NAS 의 일정표 엑셀 → 앱 반영.  작업 스케줄러가 5분마다  python3 main.py  를 실행한다.
한 번 실행되면: 최신 일정표 찾기 → (안 바뀌었으면 끝) → 읽기 → 앱에 있는 것과 비교 → 바뀐 것만 보내기.
이 프로그램은 엑셀을 읽기만 한다(수정·삭제·이동 없음). 쓰는 곳은 이 폴더의 state.json 과 log/ 뿐.
Python 3.8 이상. 따로 설치할 것 없음(엑셀 읽는 부품 openpyxl 은 vendor/ 에 같이 들어 있음)."""
import sys, os, json, time, datetime, traceback, urllib.request, urllib.error, ssl

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'vendor'))
sys.path.insert(0, HERE)


def log(msg):
    os.makedirs(os.path.join(HERE, 'log'), exist_ok=True)
    now = datetime.datetime.now()
    with open(os.path.join(HERE, 'log', now.strftime('%Y-%m') + '.log'), 'a', encoding='utf-8') as f:
        f.write(now.strftime('%Y-%m-%d %H:%M:%S ') + msg + '\n')
    print(msg)


class Api:
    """앱 서버(Supabase)의 엑셀 연동 함수와 알림 보내기만 부른다. 연결 키(token)는 관리자가 앱에서 만든 것."""

    def __init__(self, cfg):
        self.url = cfg['url'].rstrip('/'); self.key = cfg['publishable_key']; self.token = cfg['token']
        ca = os.path.join(HERE, 'vendor', 'cacert.pem')
        self.ctx = ssl.create_default_context(cafile=ca if os.path.exists(ca) else None)

    def rpc(self, name, **args):
        return self.post('/rest/v1/rpc/' + name, dict(args, p_token=self.token))

    def notify(self):
        """엑셀 반영으로 일정이 추가·변경된 사람들에게 알림 (누구에게 몇 건인지는 서버가 정함)"""
        return self.post('/functions/v1/notify', {'kind': 'xl', 'token': self.token})

    def post(self, path, args):
        body = json.dumps(args).encode('utf-8')
        req = urllib.request.Request(self.url + path, data=body, method='POST',
                                     headers={'apikey': self.key, 'Authorization': 'Bearer ' + self.key, 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(req, timeout=60, context=self.ctx) as r:
                return json.loads(r.read().decode('utf-8'))
        except urllib.error.HTTPError as e:
            body = e.read().decode('utf-8', 'replace')
            if 'bad token' in body:
                raise RuntimeError('연결 키가 맞지 않습니다. 앱 [설정 > 엑셀 연동]에서 키를 다시 만들어 config.json 의 token 에 넣어 주세요.')
            raise RuntimeError('서버 응답 %s: %s' % (e.code, body[:300]))
        except urllib.error.URLError as e:
            raise RuntimeError('앱 서버에 연결하지 못했습니다(인터넷·방화벽 확인): %s' % e.reason)


def find_files(folder):
    """일정표 폴더 바로 아래의 엑셀을 최근에 수정된 순서로. Conflict(동기화 충돌본)·임시 파일은 제외하고 개수만 센다."""
    out = []; conflicts = 0
    for n in os.listdir(folder):
        p = os.path.join(folder, n)
        if not os.path.isfile(p) or not n.lower().endswith(('.xlsx', '.xlsm')) or n.startswith(('~$', '.')):
            continue
        if 'conflict' in n.lower():
            conflicts += 1; continue
        st = os.stat(p)
        out.append((p, st.st_mtime, st.st_size))
    out.sort(key=lambda x: -x[1])
    return out[:3], conflicts


def send_notify(api):
    """알림은 덤이다. 실패해도 반영은 그대로 두고 기록만 남긴다(안 나간 알림은 다음 5분 주기에 다시 시도)."""
    try:
        r = api.notify()
        return '알림 %d명(기기 %d대 중 %d대 성공)' % (r.get('people', 0), r.get('devices', 0), r.get('sent', 0))
    except Exception as e:
        return '알림 실패: %s' % e


def run(cfg, api, state, now=None):
    from reader import read_cells
    from rules import Rules
    from build import build
    import sync
    now = now or time.time()
    cands, conflicts = find_files(cfg['folder'])
    info = {'conflicts': conflicts}
    iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat()
    if cands:
        info.update(file=os.path.basename(cands[0][0]), file_mtime=iso(cands[0][1]))
    s = api.rpc('xl_ping', p_info=info)
    if s.get('notify'):                                # 관리자가 승인해 반영한 건, 지난번에 못 보낸 알림
        log(send_notify(api))
    if not cands:
        if state.get('nofile') != 1:
            api.rpc('xl_push', p={'error': '일정표 폴더에서 엑셀 파일을 찾지 못했습니다: ' + cfg['folder']}); state['nofile'] = 1
        return '파일 없음'
    state['nofile'] = 0
    if not s['enabled']:
        return '연동 꺼짐'
    fsig = [[os.path.basename(p), int(m), z] for p, m, z in cands]
    if fsig == state.get('file') and s['dict_ver'] == state.get('dict_ver') and not s['force']:
        return '변화 없음'
    if now - cands[0][1] < s['wait_min'] * 60:
        return '저장 직후라 대기 (%d분 뒤 다시 확인)' % s['wait_min']
    pulled = api.rpc('xl_pull')
    rf = datetime.date.fromisoformat(pulled['range_from'])
    prev = rf.replace(day=1) - datetime.timedelta(days=1)      # 분기 경계에 걸친 일정이 잘리지 않게 앞 분기 시트도 같이 읽는다
    found = None; skipped = []
    for path, mtime, size in cands:                    # 가장 최근 파일부터, 일정표 양식(분기 시트·날짜 줄)인 것을 고른다
        with open(path, 'rb') as f:                    # 원본을 붙잡지 않도록 한 번에 읽어 메모리에서 연다
            data = f.read()
        if os.stat(path).st_mtime != mtime:
            return '읽는 사이 파일이 바뀌어 다음으로 미룸'
        months = set()
        try:
            cells, top, rlog = read_cells(data, since=(prev.year, prev.month), months=months)
        except Exception as e:
            cells = []; rlog = [str(e)]
        if (rf.year, rf.month) in months and cells:
            found = (path, mtime); break
        skipped.append(os.path.basename(path))
    if not found:
        raise RuntimeError('일정표 양식의 엑셀을 찾지 못했습니다(이번 분기 시트 또는 날짜 줄 없음): ' + ', '.join(skipped))
    fname = os.path.basename(found[0])
    R = Rules(pulled['dict'])
    res = build(cells, R, team=dict(known=set(pulled['people'])))
    plan = sync.to_plan(res['events'], rf)
    existing = pulled['events']
    ops, st = sync.diff(plan, existing, [dict(who=r['who'], start=r['start'], end=r['end']) for r in res['review'] if r['end'] >= rf], months)
    rv = {}
    for r in res['review']:
        if r['end'] < rf: continue
        x = rv.setdefault(r['text'], dict(text=r['text'], why=r['why'], cnt=0, sample=[]))
        x['cnt'] += 1
        if len(x['sample']) < 3: x['sample'].append(dict(who=r['who'], start=str(r['start']), end=str(r['end']), sheet=r['sheet']))
    summary = dict(st, cells=len(cells), review=len(rv), plan=len(plan), existing=len(existing), sheets=sorted('%d.%02d' % m for m in months), range_from=str(rf), skipped_files=skipped)
    out = api.rpc('xl_push', p=dict(file=fname, file_mtime=iso(found[1]), ops=ops, reviews=list(rv.values()), summary=summary))
    state['file'] = fsig; state['dict_ver'] = s['dict_ver']
    note = ' · ' + send_notify(api) if out.get('notify') else ''
    return '%s [%s]: 추가 %d, 수정 %d, 삭제 %d, 확인 필요 %d종 (기록 %s)%s' % (out['status'], fname, st['add'], st['upd'], st['dele'], len(rv), out.get('log'), note)


def check(cfg):
    """설치 확인용:  python3 main.py --check   (아무것도 반영하지 않음)"""
    print('파이썬', sys.version.split()[0], '(3.8 이상이면 됨)')
    import openpyxl; print('엑셀 읽는 부품 openpyxl', openpyxl.__version__, 'OK')
    if not os.path.isdir(cfg['folder']):
        print('✗ 일정표 폴더를 찾지 못함:', cfg['folder'], '\n  → config.json 의 folder 경로를 확인하세요. 이 프로그램을 실행하는 계정이 그 폴더를 읽을 수 있어야 합니다.'); return 1
    cands, conflicts = find_files(cfg['folder'])
    print('일정표 폴더 OK · 엑셀 %d개 (Conflict 파일 %d개 제외)' % (len(cands), conflicts))
    for p, m, z in cands: print('   ', os.path.basename(p), datetime.datetime.fromtimestamp(m).strftime('%Y-%m-%d %H:%M'), '%dKB' % (z // 1024))
    try:
        s = Api(cfg).rpc('xl_ping', p_info={'conflicts': conflicts})
    except Exception as e:
        print('✗ 앱 서버 연결 실패:', e); return 1
    print('앱 서버 연결 OK · 연동 %s · %s · 대기 %d분' % ('켜짐' if s['enabled'] else '꺼짐', '시범 모드' if s['dry_run'] else '실제 반영', s['wait_min']))
    print('→ 준비 끝. 작업 스케줄러에 5분마다 실행으로 등록하면 됩니다.')
    return 0


def main():
    try:
        cfg = json.load(open(os.path.join(HERE, 'config.json'), encoding='utf-8'))
    except Exception as e:
        print('config.json 을 읽지 못했습니다. config.example.json 을 복사해 config.json 으로 만들고 값을 채워 주세요. (%s)' % e); return 1
    if '--check' in sys.argv:                          # 결과를 log/check.txt 에도 남김 (File Station 에서 열어 볼 수 있게)
        import io, contextlib
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            try: code = check(cfg)
            except Exception as e: print('✗ 확인 중 오류:', e); code = 1
        os.makedirs(os.path.join(HERE, 'log'), exist_ok=True)
        open(os.path.join(HERE, 'log', 'check.txt'), 'w', encoding='utf-8').write(datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S\n') + buf.getvalue())
        print(buf.getvalue()); return code
    sp = os.path.join(HERE, 'state.json')
    try: state = json.load(open(sp, encoding='utf-8'))
    except Exception: state = {}
    api = Api(cfg)
    try:
        msg = run(cfg, api, state)
        if msg not in ('변화 없음', '연동 꺼짐') or '--verbose' in sys.argv: log(msg)
        code = 0
    except Exception as e:
        log('오류: ' + str(e) + '\n' + traceback.format_exc())
        try:
            if state.get('lasterr') != str(e): api.rpc('xl_push', p={'error': str(e)[:500]})
        except Exception: pass
        state['lasterr'] = str(e); code = 1
    else:
        state['lasterr'] = ''
    json.dump(state, open(sp, 'w', encoding='utf-8'), ensure_ascii=False)
    return code


if __name__ == '__main__':
    sys.exit(main())
