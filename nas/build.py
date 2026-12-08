"""3단계: 칸 → 일정.  같은 거래처·같은 업무는 사람마다 날짜가 달라도 일정 하나로 묶고(가장 이른 날~가장 늦은 날),
사람은 각자 투입된 기간만 가진다. 거래처 없는 일정(휴가·기타)은 사람·내용·기간이 같을 때만 묶는다."""
import datetime, collections

ONE = datetime.timedelta(days=1)


def _only_weekend_between(a, b):
    x = a + ONE
    while x < b:
        if x.weekday() < 5: return False
        x += ONE
    return True


def build(cells, rules, team=None):
    """returns dict(events, review, skipped, split).  events: [{type, client, work, start, end, status, members:[{name,start,end,role}]}]"""
    stints = []; review = []; skipped = collections.Counter(); split = []
    for c in cells:
        who = rules.person(c['who'])
        if who is None:
            skipped['알바·New 줄'] += 1; continue
        p = rules.parse(c['text'])
        if p['kind'] == 'skip':
            skipped['공휴일·빈 표시'] += 1; continue
        if team is not None and who not in team['known']:
            review.append(dict(c, who=who, why=f'사람 이름 "{who}" 이(가) 앱에 없음', items=p['items'], person=True)); continue
        if p['kind'] == 'review':
            review.append(dict(c, who=who, why=p['review'], items=p['items'])); continue
        if len(p['items']) > 1:
            split.append(dict(c, who=who, items=p['items']))
        for it in p['items']:
            stints.append(dict(who=who, type={'client': '필드', 'leave': '휴가', 'etc': '기타'}[p['kind']], client=it['client'], work=it['work'],
                               start=c['start'], end=c['end'], role=p['role'], status=p['status']))
    # (가) 같은 사람·같은 일이 주말만 사이에 두고 이어지면 한 덩어리 (분기 시트 사이, 월 경계 포함)
    stints.sort(key=lambda s: (s['who'], s['type'], s['client'], s['work'], s['status'], s['start']))
    runs = []
    for s in stints:
        l = runs[-1] if runs else None
        same = l and all(l[k] == s[k] for k in ('who', 'type', 'client', 'work', 'status'))
        if same and s['start'] <= l['end'] + ONE or (same and _only_weekend_between(l['end'], s['start']) and (s['start'] - l['end']).days <= 3):
            l['end'] = max(l['end'], s['end']); l['role'] = l['role'] or s['role']
        else:
            runs.append(dict(s))
    # (나) 거래처 일정: 같은 거래처·업무이고 기간이 겹치거나 맞닿으면 한 일정. 한 사람이 떨어진 두 기간을 가지면 일정을 나눔
    events = []
    cl = [r for r in runs if r['client']]
    cl.sort(key=lambda r: (r['client'], r['work'], r['status'], r['start'], r['end']))
    cur = None
    for r in cl:
        key = (r['client'], r['work'], r['status'])
        if cur and cur['key'] == key and r['start'] <= cur['end'] and r['who'] not in cur['m']:
            cur['end'] = max(cur['end'], r['end']); cur['m'][r['who']] = r
        else:
            cur = dict(key=key, type='필드', client=r['client'], work=r['work'], status=r['status'], start=r['start'], end=r['end'], m={r['who']: r}); events.append(cur)
    # (다) 거래처 없는 일정: 내용·기간이 같으면 한 일정
    oth = collections.OrderedDict()
    for r in sorted([r for r in runs if not r['client']], key=lambda r: (r['start'], r['work'], r['who'])):
        e = oth.setdefault((r['type'], r['work'], r['start'], r['end']), dict(type=r['type'], client='', work=r['work'], status=r['status'], start=r['start'], end=r['end'], m={}))
        e['m'][r['who']] = r
    out = []
    for e in events + list(oth.values()):
        mem = [dict(name=w, start=r['start'], end=r['end'], role=r['role']) for w, r in e['m'].items()]
        out.append(dict(type=e['type'], client=e['client'], work=e['work'], status=e['status'], start=e['start'], end=e['end'], members=mem))
    out.sort(key=lambda e: (e['start'], e['client'], e['work']))
    return dict(events=out, review=review, skipped=dict(skipped), split=split)
