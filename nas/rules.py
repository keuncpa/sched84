"""2단계: 칸에 적힌 글자 → 뜻.  '가나 다라' → [가나전자, 다라산업] 처럼 읽는다.
규칙이 바뀌면 고칠 곳은 두 군데뿐:
  · 표기(약칭·오타·새 거래처) → dict.json 사전만 고친다 (코드 수정 없음)
  · 읽는 방식 자체 → 이 파일의 번호 붙은 규칙 함수. 고친 뒤 tests/cases.json 과 실제 엑셀로 다시 돌려 달라진 칸을 확인한다.
추측하지 않는 것이 원칙: 확실하지 않으면 review(확인 필요)로 넘긴다."""
import re, json

WORDCH = r'0-9A-Za-z가-힣'
SEP = r'[\s,/&·+_\-]'


class Rules:
    def __init__(self, d):
        self.d = d
        # 거래처의 정식 이름은 사전에 따로 안 적어도 항상 알아봄
        self.clients = [(c['name'], [re.compile(p, re.I) for p in [re.escape(c['name'])] + c['patterns']]) for c in d['clients']]
        self.holiday = re.compile(d['holiday']); self.leave = re.compile(d['leave'], re.I); self.etc = re.compile(d['etc'])
        self.skip_rows = re.compile(d['skip_rows'])
        ww = sorted(d['work_words'], key=len, reverse=True)
        self.work_start = re.compile(r'^[\s(]*(?:' + '|'.join(re.escape(w) for w in ww) + r')', re.I)
        self.work_only = re.compile(r'^(?:(?:' + '|'.join(re.escape(w) for w in ww) + r')|[\s,/&·+_\-()]|\d+차?)+$', re.I)

    @classmethod
    def load(cls, path):
        return cls(json.load(open(path, encoding='utf-8')))

    # 규칙 1. 사람 이름: 뒤 숫자('김중효2') 떼고, 사전의 다른 표기(오타)를 바로잡음
    def person(self, who):
        if self.skip_rows.match(who):
            return None
        n = re.sub(r'\s*\d+$', '', who).strip()
        return self.d['people'].get(n, n)

    # 규칙 2. 꾸밈 표시 떼기: Inc(인차지), (확정)/(완료)는 버리고, (예정)/(연기)는 상태로 따로 둠
    def strip_marks(self, t):
        t = re.sub(r'\s+', ' ', t).strip(); role = ''; status = ''
        if re.search(r'(^IN\s)|[_\-( ]\s*\b(In-?charge|Inc)\b\)?', t, re.I):
            role = '인차지'; t = re.sub(r'^IN\s|\s*[_\-(]?\s*\b(In-?charge|Inc)\b\)?', '', t, flags=re.I).strip()
        t = re.sub(r'\s*\((확정|완료)\)\s*', ' ', t).strip()
        m = re.search(r'\(?(예정|연기)\)?$', t)
        if m and (m.group(0).startswith('(') or re.search(SEP + r'(예정|연기)$', t)):
            status = m.group(1); t = t[:m.start()].strip()
        return re.sub(r'\s+', ' ', t), role, status

    # 규칙 3. 거래처 찾기: 사전의 모든 표기를 찾아서, 겹치면 긴 것을 고름 ('가나물류센터' > '가나')
    def find_clients(self, t):
        cand = []
        for name, pats in self.clients:
            for p in pats:
                for m in p.finditer(t):
                    if m.end() > m.start():
                        cand.append((m.start(), m.end(), name))
        cand.sort(key=lambda x: (-(x[1] - x[0]), x[0]))
        taken = []
        for s, e, n in cand:
            if all(e <= ts or s >= te for ts, te, _ in taken):
                taken.append((s, e, n))
        taken.sort()
        return taken

    # 규칙 4. 업무 글자 다듬기: 앞뒤 구분 기호, 통짜 괄호 벗기기
    @staticmethod
    def tidy_work(w):
        w = re.sub(r'^' + SEP + r'+|' + SEP + r'+$', '', w.strip())
        m = re.fullmatch(r'\(([^()]*)\)', w)
        if m: w = m.group(1).strip()
        w = re.sub(r'^\((.*)$', r'\1', w) if w.count('(') > w.count(')') else w
        w = re.sub(r'^(.*)\)$', r'\1', w) if w.count(')') > w.count('(') else w
        return re.sub(r'\s+', ' ', w).strip(' ,/&_-')

    def parse(self, text):
        """칸 글자 하나 → dict(kind, items, role, status, review)
        kind: 'skip'(공휴일 등) | 'client' | 'leave' | 'etc' | 'review'.  items: [{client, work}]  review: 확인이 필요한 이유(없으면 '')"""
        raw = re.sub(r'\s+', ' ', text).strip()
        if raw in self.d['exact']:                                   # 규칙 0. 관리자가 직접 정해 준 칸은 그대로
            ex = self.d['exact'][raw]
            return dict(ex, role=ex.get('role', ''), status=ex.get('status', ''), review='')
        t, role, status = self.strip_marks(raw)
        base = dict(role=role, status=status, review='', items=[])
        if not re.search('[' + WORDCH + ']', t) or len(t) < 2:
            return dict(base, kind='skip')
        if self.holiday.search(t.replace(' ', '')):
            return dict(base, kind='skip')
        hits = self.find_clients(t)
        if not hits:                                                 # 규칙 5. 거래처가 없으면 휴가/기타 단어로만 분류, 아니면 확인 필요
            if self.leave.search(t): return dict(base, kind='leave', items=[dict(client='', work=t)])
            if self.etc.search(t) or self.work_only.match(t): return dict(base, kind='etc', items=[dict(client='', work=t)])   # 업무 단어만 적힌 칸('XBRL', '현금실사')도 기타
            return dict(base, kind='review', review='거래처를 못 찾음', items=[dict(client='', work=t)])
        if len(hits) == 1:                                           # 규칙 6. 거래처가 하나면: 거래처 이름을 뺀 나머지가 업무 ('평가(가나 2공장)' → 평가(2공장))
            s0, e0, n0 = hits[0]; head, tail = t[:s0], t[e0:]
            glued = ''
            if tail and re.match('[' + WORDCH + ']', tail) and not self.work_start.match(tail):      # 규칙 7. 이름에 글자를 붙여 쓴 경우: 아는 업무 단어로 시작하면 업무, 아니면 다른 이름일 수 있어 확인 필요
                glued = f'"{n0}" 뒤에 붙은 "{re.split(SEP, tail)[0]}" — 다른 거래처 이름일 수 있음'
            if re.search('[가-힣A-Za-z]$', head) and not self.work_start.match(head):
                glued = glued or f'"{n0}" 앞에 붙은 "{head.strip()}" — 다른 거래처 이름일 수 있음'
            w = re.sub(r'^\d+(?=\s|$)', '', head).strip() + ' ' + tail if re.search('[' + WORDCH + ']', head) and not re.fullmatch(r'\s*\d+\s*', head) else tail
            w = re.sub(r'\(\s+', '(', w); w = re.sub(r'\s+\)', ')', w); w = re.sub(r'\(\s*\)', '', w)
            return dict(base, kind='review' if glued else 'client', review=glued, items=[dict(client=n0, work=self.tidy_work(w))])
        # 규칙 8. 거래처가 여럿이면: 거래처 바로 뒤 글자는 그 거래처의 업무. 맨 뒤에만 업무가 있으면 모두에게 붙임 ('프리뉴, 뱅크 세무조정')
        #         업무인지 다른 이름인지 알 수 없는 글자가 섞여 있거나, 괄호 안에 거래처가 들어 있으면 추측하지 않고 확인 필요
        segs = []; head = t[:hits[0][0]]; why = ''
        for i, (s, e, n) in enumerate(hits):
            nxt = hits[i + 1][0] if i + 1 < len(hits) else len(t)
            segs.append((n, t[e:nxt]))
            if t[:s].count('(') > t[:s].count(')'): why = why or '괄호 안에 거래처가 들어 있음'
        if re.search('[' + WORDCH + ']', head): why = why or f'맨 앞의 "{head.strip()}" 가 어느 거래처 것인지 알 수 없음'
        works = [self.tidy_work(seg) for _, seg in segs]
        for (n, _), w in zip(segs, works):
            if w and not self.work_start.match(w): why = why or f'"{w}" 가 업무인지 다른 거래처 이름인지 알 수 없음'
        if works[-1] and not any(works[:-1]):
            works = [works[-1]] * len(works)
        glued = why
        items = []; seen = set()
        for (n, _), w in zip(segs, works):
            if (n, w) not in seen:
                seen.add((n, w)); items.append(dict(client=n, work=w))
        return dict(base, kind='review' if glued else 'client', review=glued, items=items)
