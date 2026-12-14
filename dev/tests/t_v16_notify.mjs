// v16(엑셀 연동 알림) DB 검증: 누가 몇 건으로 알림을 받는지 7가지 경우.
// 준비: npm install @electric-sql/pglite  (Postgres 를 설치하지 않고 돌리는 내장 DB)
// 실행: node dev/tests/t_v16_notify.mjs <저장소 폴더>
// 사람·거래처 이름은 모두 가짜(가/나/다/라, 갑/을/병).
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({length: 15} /* v2..v16 */, (_, i) => `schema_v${i + 2}.sql`)]) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
const q = async (s, p) => (await db.query(s, p)).rows;
const one = async (s, p) => Object.values((await q(s, p))[0])[0];
let fail = 0;
const eq = (name, got, want) => { const a = JSON.stringify(got), b = JSON.stringify(want); if (a === b) console.log('OK  ', name); else { fail++; console.log('FAIL', name, '\n   got ', a, '\n   want', b); } };
const d = n => { const t = new Date(Date.now() + 9 * 3600e3 + n * 86400e3); return t.toISOString().slice(0, 10); };

// 사람 4명: 가(관리자), 나, 다, 라(퇴사)
const ids = {};
for (const n of ['가', '나', '다', '라']) {
  const id = await one("insert into auth.users (raw_user_meta_data) values ($1) returning id", [JSON.stringify({ name: n })]);
  await db.query("insert into public.profiles (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [id, n]);
  await db.query("update public.profiles set approved = true, pending = false, is_admin = $2, left_at = $3 where id = $1", [id, n === '가', n === '라' ? new Date() : null]);
  ids[n] = id;
}
const sub = (n, k) => db.query("insert into public.push_subscriptions (user_id, endpoint, p256dh, auth) values ($1, $2, repeat('p', 87), repeat('a', 22))", [ids[n], `https://push.example/${k}`]);
await sub('가', 'ga1'); await sub('나', 'na1'); await sub('나', 'na2'); await sub('다', 'da1'); await sub('라', 'ra1');
await db.query("select set_config('request.jwt.claim.sub', $1, false)", [ids['가']]);
const token = await one("select public.xl_token_new()");
await db.query("select public.xl_settings($1)", [JSON.stringify({ enabled: true, dry_run: false })]);

const mem = (n, s, e) => ({ name: n, start: d(s), end: d(e), role: '' });
const push = async ops => await one("select public.xl_push($1, $2)", [token, JSON.stringify({ file: 't.xlsx', ops, reviews: [], summary: {} })]);
const ping = async () => (await one("select public.xl_ping($1)", [token])).notify;
const take = async () => { const r = await one("select public.xl_notify_take($1)", [token]); return r.map(x => ({ who: x.subs.map(s => s.endpoint.split('/').pop()).sort().join('+'), a: x.a, u: x.u, d: x.d })).sort((x, y) => x.who.localeCompare(y.who)); };
const lastNotify = async () => { const n = await one("select notify from public.xl_log order by id desc limit 1"); if (!n) return null; const o = {}; for (const [k, v] of Object.entries(n)) o[Object.keys(ids).find(x => ids[x] === k)] = `a${v.a}u${v.u}d${v.d}`; return Object.fromEntries(Object.entries(o).sort()); };
const evId = async title => await one("select id from public.events where title = $1 and deleted_at is null", [title]);

// 1) 새 일정 3개: 앞으로 올 것(가·나·다), 이미 지난 것(나), 앞으로 올 것(나·라=퇴사)
let r = await push([
  { op: 'add', type: '필드', client: '갑', title: '감사', start: d(10), end: d(12), members: [mem('가', 10, 12), mem('나', 10, 12), mem('다', 10, 12)], sig: { k: 1 } },
  { op: 'add', type: '필드', client: '을', title: '지난일', start: d(-20), end: d(-18), members: [mem('나', -20, -18)], sig: { k: 2 } },
  { op: 'add', type: '필드', client: '병', title: '실사', start: d(5), end: d(5), members: [mem('나', 5, 5), mem('라', 5, 5)], sig: { k: 3 } },
]);
eq('1 바로 반영', [r.status, r.notify, r.result.added, 'notify' in r.result], ['ok', true, 3, false]);
eq('1 기록된 대상(지난 일정 제외)', await lastNotify(), { '가': 'a1u0d0', '나': 'a2u0d0', '다': 'a1u0d0', '라': 'a1u0d0' });
eq('1 ping 이 알림 있음', await ping(), true);
eq('1 내보내기: 사람당 한 통, 퇴사자 제외, 기기 2대는 같이', await take(), [{ who: 'da1', a: 1, u: 0, d: 0 }, { who: 'ga1', a: 1, u: 0, d: 0 }, { who: 'na1+na2', a: 2, u: 0, d: 0 }]);
eq('1 두 번 안 나감', [await ping(), await take()], [false, []]);

// 2) 인원만 바뀜: 다 빠짐, 나 기간 줄어듦, 가 그대로 → 가에게는 안 감
const e1 = await evId('감사');
r = await push([{ op: 'upd', id: e1, type: '필드', client: '갑', title: '감사', start: d(10), end: d(12), members: [mem('가', 10, 12), mem('나', 11, 12)], sig: { k: 4 } }]);
eq('2 인원만 변경', await lastNotify(), { '나': 'a0u1d0', '다': 'a0u0d1' });
await take();

// 3) 일정 자체가 바뀜(날짜) + 새로 들어온 사람 → 기존 인원 전원 변경, 새 사람은 추가
r = await push([{ op: 'upd', id: e1, type: '필드', client: '갑', title: '감사', start: d(11), end: d(13), members: [mem('가', 11, 13), mem('나', 11, 13), mem('다', 11, 13)], sig: { k: 5 } }]);
eq('3 날짜 변경', await lastNotify(), { '가': 'a0u1d0', '나': 'a0u1d0', '다': 'a1u0d0' });

// 4) 같은 내용 다시(sig 만 다름) → 알림 없음.  이어서 안 보낸 3)과 합쳐지는지
r = await push([{ op: 'upd', id: e1, type: '필드', client: '갑', title: '감사', start: d(11), end: d(13), members: [mem('가', 11, 13), mem('나', 11, 13), mem('다', 11, 13)], sig: { k: 6 } }]);
eq('4 내용 같으면 알림 없음', [r.notify, await lastNotify()], [false, null]);
const e3 = await evId('실사');
r = await push([{ op: 'upd', id: e3, type: '필드', client: '병', title: '재고실사', start: d(5), end: d(5), members: [mem('나', 5, 5), mem('라', 5, 5)], sig: { k: 7 } }]);
eq('4 안 보낸 기록 두 개가 한 통으로', await take(), [{ who: 'da1', a: 1, u: 0, d: 0 }, { who: 'ga1', a: 0, u: 1, d: 0 }, { who: 'na1+na2', a: 0, u: 2, d: 0 }]);

// 5) 삭제: 앞으로 올 일정은 알림, 지난 일정은 조용히
r = await push([{ op: 'del', id: e1 }, { op: 'del', id: await evId('지난일') }]);
eq('5 삭제', [r.result.trashed, await lastNotify()], [2, { '가': 'a0u0d1', '나': 'a0u0d1', '다': 'a0u0d1' }]);
await take();

// 6) 30건 초과 흉내(max_ops 1): 승인 대기 → 승인하면 그때 기록, 다음 ping 에 잡힘
await db.query("select public.xl_settings($1)", [JSON.stringify({ max_ops: 1 })]);
r = await push([
  { op: 'add', type: '필드', client: '갑', title: '기말', start: d(30), end: d(31), members: [mem('가', 30, 31), mem('다', 30, 31)], sig: { k: 8 } },
  { op: 'add', type: '휴가', client: '', title: '휴가', start: d(40), end: d(40), members: [mem('다', 40, 40)], sig: { k: 9 } },
]);
eq('6 승인 대기 중에는 알림 없음', [r.status, r.notify, await lastNotify(), await ping()], ['held', false, null, false]);
const res = await one("select public.xl_decide($1, true)", [r.log]);
eq('6 승인 후', ['notify' in res, res.added, await lastNotify(), await ping()], [false, 2, { '가': 'a1u0d0', '다': 'a2u0d0' }, true]);
eq('6 내보내기', await take(), [{ who: 'da1', a: 2, u: 0, d: 0 }, { who: 'ga1', a: 1, u: 0, d: 0 }]);

// 7) 권한: 틀린 키 거절, 기기 정리, 안쪽 함수는 밖에서 못 부름
let err = ''; try { await take.call(null); await db.query("select public.xl_notify_take('x')"); } catch (e) { err = e.message; }
eq('7 틀린 키 거절', err, 'bad token');
await db.query("select public.xl_notify_prune($1, $2)", [token, ['https://push.example/na2']]);
eq('7 기기 정리', await one("select count(*)::int from public.push_subscriptions"), 4);
eq('7 실행 권한', await q("select p.proname, has_function_privilege('anon', p.oid, 'execute') anon, has_function_privilege('authenticated', p.oid, 'execute') auth from pg_proc p where p.proname in ('xl_apply','xl_bump','xl_members','xl_notify_take','xl_notify_prune','xl_decide','xl_push','xl_ping') order by 1"),
  [['xl_apply', false, false], ['xl_bump', false, false], ['xl_decide', false, true], ['xl_members', false, false], ['xl_notify_prune', true, true], ['xl_notify_take', true, true], ['xl_ping', true, true], ['xl_push', true, true]].map(([proname, anon, auth]) => ({ proname, anon, auth })));
eq('7 앱 기록 화면용 summary.result 모양 유지', Object.keys(await one("select summary->'result' from public.xl_log where status = 'ok' order by id limit 1")).sort(), ['added', 'adopted', 'missing_people', 'new_clients', 'trashed', 'updated']);
console.log(fail ? `\n실패 ${fail}건` : '\n전부 통과');
