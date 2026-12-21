// v19(알림에 변경 내역) DB 검증 + 알림 문구 확인. 실행: node dev/tests/t_v19_detail.mjs <저장소 폴더>   (준비는 t_v16_notify.mjs 와 같음)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({ length: 18 } /* v2..v19 */, (_, i) => `schema_v${i + 2}.sql`)]) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
const one = async (s, p) => Object.values((await db.query(s, p)).rows[0])[0];
let fail = 0;
const eq = (name, got, want) => { const a = JSON.stringify(got), b = JSON.stringify(want); if (a === b) console.log('OK  ', name); else { fail++; console.log('FAIL', name, '\n   got ', a, '\n   want', b); } };
const d = n => new Date(Date.now() + 9 * 3600e3 + n * 86400e3).toISOString().slice(0, 10);
const ids = {};   // 가: 관리자, 다·바: 일반
for (const [n, adm] of [['가', true], ['다', false], ['바', false]]) {
  const id = await one("insert into auth.users (raw_user_meta_data) values ($1) returning id", [JSON.stringify({ name: n })]);
  await db.query("insert into public.profiles (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [id, n]);
  await db.query("update public.profiles set approved = true, pending = false, is_admin = $2 where id = $1", [id, adm]); ids[n] = id;
}
for (const [n, k] of [['가', 'ga'], ['다', 'da'], ['바', 'ba']]) await db.query("insert into public.push_subscriptions (user_id, endpoint, p256dh, auth) values ($1, $2, repeat('p', 87), repeat('a', 22))", [ids[n], `https://push.example/${k}`]);
await db.query("select set_config('request.jwt.claim.sub', $1, false)", [ids['가']]);
const token = await one("select public.xl_token_new()");
await db.query("select public.xl_settings($1)", [JSON.stringify({ enabled: true, dry_run: false })]);
const mem = (n, a, b, role = '') => ({ name: n, start: d(a), end: d(b), role });
const op = (o, client, title, a, b, members, extra = {}) => ({ op: o, type: '필드', client, title, start: d(a), end: d(b), members, sig: { k: client + title }, ...extra });
const push = async o => await one("select public.xl_push($1, $2)", [token, JSON.stringify({ file: 't.xlsx', ops: o, reviews: [], summary: {} })]);
const take = async () => Object.fromEntries((await one("select public.xl_notify_take($1)", [token])).map(x => [(x.held ? '대기:' : '') + x.subs[0].endpoint.split('/').pop(), x]));
const evId = async t => await one("select id from public.events where title = $1 and deleted_at is null", [t]);

await push([op('add', '갑', '기말감사', 10, 12, [mem('다', 10, 12), mem('바', 11, 12)]), op('add', '', '휴가', 20, 20, [mem('다', 20, 20)], { type: '휴가' })]);
let t = await take();
eq('추가: 이름(거래처+업무)과 내 투입 기간', t.da.items, [['a', '갑 기말감사', d(10), d(12)], ['a', '휴가', d(20), d(20)]]);
eq('추가: 사람마다 자기 기간', t.ba.items, [['a', '갑 기말감사', d(11), d(12)]]);
eq('건수는 그대로', [t.da.a, t.da.u, t.da.d, t.ba.a], [2, 0, 0, 1]);
const e1 = await evId('기말감사');
await push([op('upd', '갑', '기말감사', 11, 13, [mem('다', 11, 13), mem('바', 11, 12)], { id: e1 })]);
t = await take();
eq('변경: 내 기간이 바뀌면 예전 기간도', t.da.items, [['u', '갑 기말감사', d(11), d(13), d(10), d(12)]]);
eq('변경: 내 기간이 그대로면 새 기간만', t.ba.items, [['u', '갑 기말감사', d(11), d(12)]]);
await push([op('upd', '갑', '기말감사', 11, 13, [mem('다', 11, 13)], { id: e1 })]);
t = await take();
eq('빠진 사람에게는 삭제로, 남은 사람에게는 안 감', [t.ba.items, t.da], [[['d', '갑 기말감사', d(11), d(12)]], undefined]);
await push([{ op: 'del', id: e1, was: { client: '갑', title: '기말감사', start: d(11), end: d(13), who: ['다'] } }]);
t = await take();
eq('삭제: 지워진 일정 이름', t.da.items, [['d', '갑 기말감사', d(11), d(13)]]);
// 여러 번 반영이 쌓였다가 한 번에 나갈 때: 다섯 건까지, 건수는 전부
await push(Array.from({ length: 4 }, (_, i) => op('add', '을', '업무' + i, 30 + i, 30 + i, [mem('다', 30 + i, 30 + i)])));
await push(Array.from({ length: 4 }, (_, i) => op('add', '병', '업무' + i, 40 + i, 40 + i, [mem('다', 40 + i, 40 + i)])));
t = await take();
eq('쌓인 것: 건수 8, 내역 5건(먼저 반영된 것부터)', [t.da.a, t.da.items.map(x => x[1])], [8, ['을 업무0', '을 업무1', '을 업무2', '을 업무3', '병 업무0']]);
await push(Array.from({ length: 12 }, (_, i) => op('add', '정', '많음' + i, 50, 50, [mem('다', 50, 50)])));
eq('한 번에 많아도 기록에는 여덟 건까지만', await one("select jsonb_array_length(notify->$1->'items') from public.xl_log order by id desc limit 1", [ids['다']]), 8);
await take();
// 예전(v18) 모양 기록이 남아 있어도 그대로 나감
await db.query("insert into public.xl_log (file, status, summary, ops, notify) values ('old.xlsx', 'ok', '{}', '[]', $1)", [JSON.stringify({ [ids['다']]: { a: 1, u: 2, d: 0 } })]);
t = await take(); eq('내역 없는 예전 기록: 건수만, 내역은 빈 목록', [t.da.a, t.da.u, t.da.items], [1, 2, []]);
// 승인 대기: 거래처별 건수
const many = [...Array.from({ length: 14 }, (_, i) => op('add', '무', '대기' + i, 60, 60, [mem('다', 60, 60)])), ...Array.from({ length: 9 }, (_, i) => op('add', '기', '대기' + i, 61, 61, [mem('다', 61, 61)])),
  ...Array.from({ length: 5 }, (_, i) => op('add', '', '휴가', 62 + i, 62 + i, [mem('다', 62 + i, 62 + i)], { type: '휴가', sig: { k: '휴가' + i } })), ...Array.from({ length: 2 }, (_, i) => op('add', '경', '대기' + i, 63, 63, [mem('다', 63, 63)])),
  { op: 'del', id: await evId('업무0'), was: { client: '신', title: '업무0', start: d(30), end: d(30), who: ['다'] } }];
const r = await push(many); t = await take();
eq('승인 대기: 많은 순 세 곳 + 전체 묶음 수', [r.status, t['대기:ga'].groups, t['대기:ga'].gn, [t['대기:ga'].a, t['대기:ga'].u, t['대기:ga'].d]], ['held', [['무', 14], ['기', 9], ['휴가', 5]], 5, [30, 0, 1]]);
eq('권한 유지', [await one("select has_function_privilege('anon', 'public.xl_notify_take(text)', 'execute')"), await one("select has_function_privilege('anon', 'public.xl_apply(jsonb)', 'execute')"), await one("select has_function_privilege('anon', 'public.xl_note(jsonb,text,text,jsonb)', 'execute')")], [true, false, false]);

// 알림 문구: server/notify.ts 의 문구 부분만 떼어 그대로 실행
const src = fs.readFileSync(repo + '/server/notify.ts', 'utf8').replace(/\r\n/g, '\n');
const helpers = src.slice(src.indexOf('function sd('), src.indexOf('function message('));
const loop = src.slice(src.indexOf('      const parts = [];'), src.indexOf('      for (const s of u.subs)'));
const say = new Function('u', 'APP_URL', 'stamp', helpers + loop + '\n return JSON.parse(payload);');
const m = (u) => { const p = say(u, 'x', 1); return [p.title, p.body]; };
eq('문구: 내 일정', m({ a: 1, u: 1, d: 0, items: [['a', '갑 기말감사', '2027-01-11', '2027-01-13'], ['u', '을 반기검토', '2027-02-02', '2027-02-02', '2027-02-01', '2027-02-03']] }),
  ['내 일정 2건이 추가·변경되었습니다', '추가 · 갑 기말감사 1.11~1.13\n변경 · 을 반기검토 2.1~2.3 → 2.2']);
eq('문구: 여섯 건 이상이면 네 줄 + 외 n건', m({ a: 8, u: 0, d: 0, items: Array.from({ length: 5 }, (_, i) => ['a', '갑 ' + i, '2027-01-11', '2027-01-11']) })[1].split('\n').slice(3), ['추가 · 갑 3 1.11', '외 4건']);
eq('문구: 내역 없는 예전 기록', m({ a: 1, u: 2, d: 0 }), ['내 일정 3건이 추가·변경되었습니다', '추가 1 · 변경 2']);
eq('문구: 승인 대기', m({ held: true, again: false, a: 30, u: 0, d: 1, groups: [['무', 14], ['기', 9], ['휴가', 5]], gn: 5 }), ['엑셀 일정 31건이 승인 대기 중입니다', '추가 30 · 삭제 1 · 설정에서 확인해 주세요\n무 14 · 기 9 · 휴가 5 외 2곳']);
console.log(fail ? `\n실패 ${fail}건` : '\n모두 통과'); process.exit(fail ? 1 : 0);
