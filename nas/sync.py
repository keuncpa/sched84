"""4단계: 엑셀에서 읽은 일정(plan) ↔ 앱에 있는 '엑셀에서 온 일정'(existing) 비교 → 바꿀 것(ops)만 고른다.
앱에서 직접 만든 일정은 existing 에 들어오지 않으므로 건드릴 수 없다."""
import datetime, json

ONE = datetime.timedelta(days=1)


def _d(x):
    return x if isinstance(x, datetime.date) else datetime.date.fromisoformat(str(x)[:10])


def sig_of(type_, client, title, start, end, members):
    """일정 하나의 '모습'. 이게 같으면 같은 일정 내용."""
    s, e = _d(start), _d(end)
    ms = sorted([m['name'], str(max(_d(m['start']), s)), str(min(_d(m['end']), e)), m.get('role') or ''] for m in members)
    return {'y': type_, 'c': client or '', 't': title or '', 's': str(s), 'e': str(e), 'm': ms}


def to_plan(events, range_from):
    """build() 결과 → 반영 계획. 제목 = 업무(+상태 표시).  range_from 이전에 끝난 일정은 다루지 않는다."""
    out = []
    for ev in events:
        if ev['end'] < range_from:
            continue
        title = (ev['work'] or '') + (('(' + ev['status'] + ')') if ev['status'] else '')
        if not ev['client'] and not title:
            continue
        p = dict(type=ev['type'], client=ev['client'], title=title[:60], start=ev['start'], end=ev['end'],
                 members=[dict(name=m['name'], start=m['start'], end=m['end'], role=m['role']) for m in ev['members']])
        out.append(p)
    return out


def _overlap(a, b):
    s, e = max(_d(a['start']), _d(b['start'])), min(_d(a['end']), _d(b['end']))
    return (e - s).days + 1 if e >= s else 0


def _names(x):
    return {m['name'] for m in x['members']}


def _months(s, e):
    s, e = _d(s), _d(e); out = set(); y, m = s.year, s.month
    while (y, m) <= (e.year, e.month):
        out.add((y, m)); m += 1
        if m == 13: y, m = y + 1, 1
    return out


def diff(plan, existing, review_cells, covered_months):
    """returns (ops, stats).
    review_cells: 확인 필요로 빠진 칸들 [{who,start,end}] — 그 사람·그 날짜에 걸린 기존 일정은 지우지 않는다(못 읽은 것이지 없어진 게 아님).
    covered_months: 엑셀에 시트가 있는 (년,월) — 시트가 없는 달의 기존 일정도 지우지 않는다."""
    cover = set()
    for c in review_cells:
        x = _d(c['start'])
        while x <= _d(c['end']):
            cover.add((c['who'], x)); x += ONE

    def under_review(ev, only=None):
        for m in ev['members']:
            if only and m['name'] != only: continue
            x = _d(m['start'])
            while x <= _d(m['end']):
                if (m['name'], x) in cover: return True
                x += ONE
        return False

    left_p = list(range(len(plan))); left_e = list(range(len(existing))); pairs = []
    # 1차: 유형·거래처·제목이 같고 기간이 겹치는 것 (거래처 없는 일정은 사람도 겹쳐야)
    for pi in list(left_p):
        P = plan[pi]; best = None
        for ei in left_e:
            E = existing[ei]
            if (E['type'], E['client'], E['title']) != (P['type'], P['client'], P['title']): continue
            ov = _overlap(P, E)
            if ov <= 0 or (not P['client'] and not (_names(P) & _names(E))): continue
            sc = (ov, len(_names(P) & _names(E)))
            if best is None or sc > best[0]: best = (sc, ei)
        if best:
            pairs.append((pi, best[1])); left_p.remove(pi); left_e.remove(best[1])
    # 2차: 같은 거래처인데 제목만 다른 것 — 기간과 사람이 겹치면 같은 일정의 수정으로 봄
    for pi in list(left_p):
        P = plan[pi]; best = None
        if not P['client']: continue
        for ei in left_e:
            E = existing[ei]
            if (E['type'], E['client']) != (P['type'], P['client']): continue
            ov = _overlap(P, E); common = len(_names(P) & _names(E))
            if ov <= 0 or common == 0: continue
            if best is None or (ov, common) > best[0]: best = ((ov, common), ei)
        if best:
            pairs.append((pi, best[1])); left_p.remove(pi); left_e.remove(best[1])

    ops = []; st = dict(add=0, upd=0, dele=0, adopt=0, same=0, kept_review=0, kept_nosheet=0, overwrote=0)
    for pi, ei in pairs:
        P, E = plan[pi], existing[ei]
        have = _names(P)
        for m in E['members']:                       # 확인 필요 칸 때문에 계획에서 빠진 사람은 그대로 둔다
            if m['name'] not in have and under_review(E, m['name']):
                P['members'].append(dict(m))
        psig = sig_of(P['type'], P['client'], P['title'], P['start'], P['end'], P['members'])
        dsig = sig_of(E['type'], E['client'], E['title'], E['start'], E['end'], E['members'])
        xsig = E.get('sig') or dsig                  # 예전에 손으로 옮긴 일정은 지금 모습을 엑셀 모습으로 본다
        if psig == xsig:
            if not E.get('sig'):
                ops.append(dict(op='adopt', id=E['id'], sig=psig)); st['adopt'] += 1
            else:
                st['same'] += 1
            continue
        over = dsig != xsig                          # 앱에서 손댄 일정인데 엑셀도 바뀜 → 엑셀 기준
        ops.append(dict(op='upd', id=E['id'], type=P['type'], client=P['client'], title=P['title'], start=str(P['start']), end=str(P['end']),
                        members=[dict(name=m['name'], start=str(m['start']), end=str(m['end']), role=m.get('role') or '') for m in P['members']],
                        sig=psig, overwrote=over, was=dict(title=E['title'], start=str(E['start']), end=str(E['end']), who=sorted(_names(E)))))
        st['upd'] += 1; st['overwrote'] += 1 if over else 0
    for pi in left_p:
        P = plan[pi]
        ops.append(dict(op='add', type=P['type'], client=P['client'], title=P['title'], start=str(P['start']), end=str(P['end']),
                        members=[dict(name=m['name'], start=str(m['start']), end=str(m['end']), role=m.get('role') or '') for m in P['members']],
                        sig=sig_of(P['type'], P['client'], P['title'], P['start'], P['end'], P['members'])))
        st['add'] += 1
    for ei in left_e:
        E = existing[ei]
        if not _months(E['start'], E['end']) <= covered_months: st['kept_nosheet'] += 1; continue
        if under_review(E): st['kept_review'] += 1; continue
        ops.append(dict(op='del', id=E['id'], was=dict(client=E['client'], title=E['title'], start=str(E['start']), end=str(E['end']), who=sorted(_names(E)))))
        st['dele'] += 1
    return ops, st
