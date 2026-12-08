"""1단계: 엑셀 → 칸 목록.  일정표 분기 시트(예: 26.10月~12月)에서 '누가, 며칠~며칠, 뭐라고 적었나'만 뽑는다.
여기는 엑셀의 '모양'(시트 이름, 날짜 줄, 병합, 색)만 다룬다. 글자를 해석하는 규칙은 rules.py."""
import re, datetime, colorsys, openpyxl

THEME = ['FFFFFF', '000000', 'EEECE1', '1F497D', '4F81BD', 'C0504D', '9BBB59', '8064A2', '4BACC6', 'F79646']
WEEKEND_FILLS = {'FDEADA', 'FDE9D9', 'FCE4D6'}


def _tint(hexc, t):
    r, g, b = [int(hexc[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    h, l, s = colorsys.rgb_to_hls(r, g, b)
    l = l * (1 + t) if t < 0 else l * (1 - t) + t
    r, g, b = colorsys.hls_to_rgb(h, l, s)
    return '%02X%02X%02X' % (round(r * 255), round(g * 255), round(b * 255))


def _fill(c):
    try:
        if c.fill.fill_type != 'solid':
            return None
        f = c.fill.fgColor
        if f.type == 'rgb':
            v = f.rgb[-6:]
        elif f.type == 'theme':
            v = _tint(THEME[f.theme], f.tint or 0)
        else:
            return 'IDX%s' % f.indexed
        return None if v == 'FFFFFF' else v
    except Exception:
        return None


def sheet_period(name):
    """시트 이름 '26.10月~12月' → (2026, 10, 12). 분기 시트가 아니면 None."""
    m = re.match(r'(\d{2,4})\.\s*(\d+)\s*月?\s*[-~]\s*(\d+)', name.replace(' ', ''))
    if not m:
        return None
    y = int(m.group(1)); y = y + 2000 if y < 100 else y
    return y, int(m.group(2)), int(m.group(3))


def read_cells(src, since=None, months=None):
    """returns (cells, top, log).  cells: 사람 줄의 칸들 [{sheet,row,who,start,end,text,fill}], top: 위쪽 '거래처/주간업무' 줄, log: 못 읽은 시트 등.
    src: 파일 경로 또는 파일 내용(bytes).  since=(년,월) 이면 그 분기부터만 읽는다.  months: set 을 넘기면 읽은 (년,월)을 담아 준다."""
    import io
    op = (lambda: io.BytesIO(src)) if isinstance(src, (bytes, bytearray)) else (lambda: src)
    wv = openpyxl.load_workbook(op(), data_only=True)   # 값
    ws = openpyxl.load_workbook(op())                   # 서식·병합
    cells, top, log = [], [], []
    for name in ws.sheetnames:
        per = sheet_period(name)
        if not per:
            continue
        y, ma, mb = per
        if since and (y, mb) < tuple(since):
            continue
        S, V = ws[name], wv[name]
        merged = {}
        for mr in S.merged_cells.ranges:
            for r in range(mr.min_row, mr.max_row + 1):
                for c in range(mr.min_col, mr.max_col + 1):
                    merged[(r, c)] = mr
        heads = []   # 1,2,3…이 이어지는 날짜 줄
        for r in range(1, S.max_row + 1):
            nums = [(c, V.cell(r, c).value) for c in range(1, min(S.max_column, 45) + 1)
                    if isinstance(V.cell(r, c).value, (int, float)) and not isinstance(V.cell(r, c).value, bool)]
            seq = [(c, int(v)) for c, v in nums if 1 <= v <= 31 and float(v) == int(v)]
            if len(seq) >= 26 and seq[0][1] == 1 and all(seq[i + 1][1] == seq[i][1] + 1 and seq[i + 1][0] == seq[i][0] + 1 for i in range(len(seq) - 1)):
                heads.append((r, seq))
        if not heads:
            log.append(f'{name}: 날짜 줄을 못 찾음'); continue
        for bi, (hr, seq) in enumerate(heads):
            c1 = seq[0][0]; namecol = c1 - 1; lab = None
            for rr in (hr, hr + 1, hr - 1):
                for cc in range(1, c1):
                    v = V.cell(rr, cc).value if rr >= 1 else None
                    if isinstance(v, str) and re.match(r'^\s*\d+\s*월', v):
                        lab = int(re.match(r'^\s*(\d+)', v).group(1))
            month = lab if lab else ma + bi
            if months is not None: months.add((y, month))
            if lab is None:
                log.append(f'{name}: {bi + 1}번째 표에 월 표시가 없어 {month}월로 봄')
            end_row = heads[bi + 1][0] - 1 if bi + 1 < len(heads) else S.max_row
            days = {c: d for c, d in seq}
            ndays = (datetime.date(y + (month == 12), month % 12 + 1, 1) - datetime.timedelta(days=1)).day
            for r in range(hr + 2, end_row + 1):
                b = V.cell(r, namecol).value
                mr = merged.get((r, namecol))
                if mr is not None:
                    b = V.cell(mr.min_row, mr.min_col).value
                b = b.strip() if isinstance(b, str) else (str(b) if b is not None else '')
                kind = 'top' if ('주간업무' in b or '거래처' in b) else ('person' if b and b != '구분' else None)
                if kind is None:
                    continue
                c = c1
                while c <= max(days):
                    if c not in days:
                        c += 1; continue
                    d = days[c]
                    if d > ndays:
                        break
                    cell = S.cell(r, c); val = V.cell(r, c).value; m2 = merged.get((r, c))
                    if (m2 is not None and (m2.min_row, m2.min_col) != (r, c)) or val is None or (isinstance(val, str) and not val.strip()):
                        c += 1; continue
                    f = _fill(cell); cend = c
                    if m2 is not None:
                        cend = min(m2.max_col, max(days))
                    else:   # 병합 없이 같은 색이 이어지는 빈 칸까지 한 덩어리로 (주말 색·무색 제외)
                        while (f and f not in WEEKEND_FILLS and (cend + 1) in days and days[cend + 1] <= ndays
                               and V.cell(r, cend + 1).value in (None, '') and merged.get((r, cend + 1)) is None and _fill(S.cell(r, cend + 1)) == f):
                            cend += 1
                    d2 = min(days.get(cend, d), ndays)
                    rec = dict(sheet=name, row=r, col=c, who=b, start=datetime.date(y, month, d), end=datetime.date(y, month, d2), text=str(val).strip(), fill=f)
                    (top if kind == 'top' else cells).append(rec)
                    c = cend + 1
    return cells, top, log
