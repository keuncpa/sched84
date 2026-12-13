import sys, json, datetime, os, zipfile, re, shutil
sys.path.insert(0,'/tmp/xlt'); from harness import *
from reader import read_cells
import openpyxl
tok = open('/tmp/xlt/token').read(); api = TestApi(tok); cfg = dict(folder='/tmp/xlt/folder'); state = {}
admin = sql("select id from profiles where is_admin and approved and left_at is null and not pending order by created_at limit 1")[0]
A = lambda q: sql(q, role='authenticated', sub=admin)
now = datetime.datetime(2026,12,8,16,0).timestamp(); import glob; F = [f for f in glob.glob('/tmp/xlt/folder/*.xlsx') if 'conflict' not in f.lower()][0]   # 일정표 엑셀 사본(비공개 폴더에서 복사해 둠)
os.utime(F, (now-9000, now-9000))
A("select public.xl_settings('{\"force\": true}'::jsonb)")
print('0) 기준 맞추기:', main.run(cfg, api, state, now=now))
cells, _, _ = read_cells(F, since=(2026,10))
c = [x for x in cells if x['start'] >= datetime.date(2026,12,14) and x['start'] <= datetime.date(2026,12,31) and x['text'].strip()][0]
print('   바꿀 칸:', {k: str(v) for k, v in c.items() if k in ('sheet','who','start','end','text')})
# 엑셀이 저장한 것처럼(계산된 값 유지) 그 칸의 글자만 바꾼다: sharedStrings 에 새 글자를 추가하고 그 칸만 가리키게
wb = openpyxl.load_workbook(F); ws = wb[c['sheet']]; idx = wb.sheetnames.index(c['sheet']) + 1
coord = None
for row in ws.iter_rows(min_row=c['row'], max_row=c['row']):
    for cell in row:
        if cell.value == c['text'] and coord is None: coord = cell.coordinate
z = zipfile.ZipFile(F); names = z.namelist(); blobs = {n: z.read(n) for n in names}; z.close()
wbx = blobs['xl/workbook.xml'].decode(); rels = blobs['xl/_rels/workbook.xml.rels'].decode()
rid = re.search(r'<sheet[^>]*name="%s"[^>]*r:id="([^"]+)"' % re.escape(c['sheet']), wbx).group(1)
target = re.search(r'Id="%s"[^>]*Target="([^"]+)"' % rid, rels) or re.search(r'Target="([^"]+)"[^>]*Id="%s"' % rid, rels)
sp = 'xl/' + target.group(1).lstrip('/').replace('xl/', '')
ss = blobs['xl/sharedStrings.xml'].decode(); n = len(re.findall(r'<si>|<si ', ss))
ss = ss.replace('</sst>', '<si><t>휴가</t></si></sst>')
sx = blobs[sp].decode(); m = re.search(r'(<c r="%s"[^>]*t="s"[^>]*>\s*<v>)\d+(</v>)' % coord, sx)
sx = sx[:m.start()] + m.group(1) + str(n) + m.group(2) + sx[m.end():]
blobs['xl/sharedStrings.xml'] = ss.encode(); blobs[sp] = sx.encode()
with zipfile.ZipFile(F, 'w', zipfile.ZIP_DEFLATED) as z:
    for nm in names: z.writestr(nm, blobs[nm])
os.utime(F, (now-600, now-600)); print('   %s %s: "%s" → "휴가"' % (c['sheet'], coord, c['text']))
print('1) 엑셀 한 칸 수정:', main.run(cfg, api, state, now=now))
print(sql("select o->>'op', coalesce(o->>'client', o->'was'->>'client',''), coalesce(o->>'type',''), '['||coalesce(o->>'title', o->'was'->>'title')||']', coalesce(o->>'start', o->'was'->>'start'), coalesce(o->>'end', o->'was'->>'end'), coalesce((select string_agg(m->>'name', ',') from jsonb_array_elements(o->'members') m), o->'was'->>'who'), coalesce(o->'was'->>'who','') from xl_log l, jsonb_array_elements(l.ops) o where l.id=(select max(id) from xl_log)"))
print('   ', sql("select status, (summary->'result')::text from xl_log order by id desc limit 1")[0])
# 엉뚱한 새 파일이 폴더에 있어도 일정표를 골라 읽는다
wb = openpyxl.Workbook(); wb.active['A1'] = 'x'; wb.save('/tmp/xlt/folder/다른 파일.xlsx'); os.utime('/tmp/xlt/folder/다른 파일.xlsx', (now-400, now-400))
print('2) 엉뚱한 파일이 더 최신:', main.run(cfg, api, state, now=now), '| 건너뜀:', sql("select summary->'skipped_files' from xl_log order by id desc limit 1")[0])
os.remove('/tmp/xlt/folder/다른 파일.xlsx')
