// v18(승인 대기 알림) DB 검증. 실행: node dev/tests/t_v18_held.mjs <저장소 폴더>   (준비는 t_v16_notify.mjs 와 같음)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({length: 17} /* v2..v18 */, (_, i) => `schema_v${i + 2}.sql`), 'schema_v18.sql']) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
const one = async (s, p) => Object.values((await db.query(s, p)).rows[0])[0];
let fail = 0;
const eq = (name, got, want) => { const a = JSON.stringify(got), b = JSON.stringify(want); if (a === b) console.log('OK  ', name); else { fail++; console.log('FAIL', name, '\n   got ', a, '\n   want', b); } };
const d = n => new Date(Date.now() + 9 * 3600e3 + n * 86400e3).toISOString().slice(0, 10);
const ids = {};   // 가·나: 관리자, 다: 일반, 라: 퇴사한 관리자, 마: 알림 안 켠 관리자
for (const [n, adm, left] of [['가', true], ['나', true], ['다', false], ['라', true, true], ['마', true]]) {
  const id = await one("insert into auth.users (raw_user_meta_data) values ($1) returning id", [JSON.stringify({ name: n })]);
  await db.query("insert into public.profiles (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [id, n]);
  await db.query("update public.profiles set approved = true, pending = false, is_admin = $2, left_at = $3 where id = $1", [id, adm, left ? new Date() : null]); ids[n] = id;
}
for (const [n, k] of [['가', 'ga1'], ['가', 'ga2'], ['나', 'na1'], ['다', 'da1'], ['라', 'ra1']]) await db.query("insert into public.push_subscriptions (user_id, endpoint, p256dh, auth) values ($1, $2, repeat('p', 87), repeat('a', 22))", [ids[n], `https://push.example/${k}`]);
await db.query("select set_config('request.jwt.claim.sub', $1, false)", [ids['가']]);
const token = await one("select public.xl_token_new()");
await db.query("select public.xl_settings($1)", [JSON.stringify({ enabled: true, dry_run: false })]);
const ops = (n, t = '일정') => Array.from({ length: n }, (_, i) => ({ op: 'add', type: '필드', client: '갑', title: t + i, start: d(10), end: d(10), members: [{ name: '다', start: d(10), end: d(10), role: '' }], sig: { k: t + i } }));
const push = async o => await one("select public.xl_push($1, $2)", [token, JSON.stringify({ file: 't.xlsx', ops: o, reviews: [], summary: {} })]);
const ping = async () => (await one("select public.xl_ping($1)", [token])).notify;
const take = async () => (await one("select public.xl_notify_take($1)", [token])).map(x => ({ held: !!x.held, ...(x.again ? { again: true } : {}), who: x.subs.map(s => s.endpoint.split('/').pop()).sort().join('+'), n: [x.a, x.u, x.d].join('/') })).sort((x, y) => x.who.localeCompare(y.who));
const heldId = () => one("select id from public.xl_log where status = 'held'");

let r = await push(ops(30)); eq('30건: 바로 반영', [r.status, r.notify], ['ok', true]);
eq('30건: 배정된 사람에게만, 승인 대기 알림 없음', await take(), [{ held: false, who: 'da1', n: '30/0/0' }]);
r = await push(ops(31, '나중')); eq('31건: 승인 대기 + 알릴 것 있음', [r.status, r.notify], ['held', true]);
eq('ping 도 알릴 것 있음', await ping(), true);
eq('관리자에게만 한 통씩 (일반·퇴사·알림 끈 사람 제외)', await take(), [{ held: true, who: 'ga1+ga2', n: '31/0/0' }, { held: true, who: 'na1', n: '31/0/0' }]);
eq('두 번 안 나감', [await ping(), await take()], [false, []]);
r = await push(ops(31, '나중')); eq('같은 내용으로 다시 멈추면 안 보냄', [r.status, r.notify, await ping()], ['held', false, false]);
r = await push(ops(32, '나중')); eq('내용이 달라지면 다시 보냄', [r.status, r.notify, (await take()).length], ['held', true, 2]);
// 다시 알림: 시간 규칙은 정해진 시각으로 확인 (2026-12-17 목요일, 한국 시간)
const due = async (last, now) => await one("select public.xl_held_due($1::timestamptz, $2::timestamptz)", [last, now]);
eq('다시 알림 시간 규칙', [await due(null, '2026-12-19 03:00+09'), await due('2026-12-17 13:30+09', '2026-12-17 17:29+09'), await due('2026-12-17 13:30+09', '2026-12-17 17:30+09'), await due('2026-12-17 17:30+09', '2026-12-17 21:30+09'),
  await due('2026-12-17 17:30+09', '2026-12-18 08:59+09'), await due('2026-12-17 17:30+09', '2026-12-18 09:00+09'), await due('2026-12-18 17:30+09', '2026-12-19 12:00+09'), await due('2026-12-18 17:30+09', '2026-12-21 09:00+09')],
  [true, false, true, false, false, true, false, true]);
// 아래는 테스트를 언제 돌려도 같게, 시간대 조건만 뺀 규칙으로 바꿔서 흐름을 봄
await db.exec("create or replace function public.xl_held_due(p_last timestamptz, p_now timestamptz default now()) returns boolean language sql stable set search_path = '' as $$ select p_last is null or p_last <= p_now - interval '4 hours' $$");
const age = h => db.query("update public.xl_log set held_notified_at = now() - make_interval(hours => $1) where status = 'held'", [h]);
await age(3); eq('3시간 지남: 아직 안 보냄', [await ping(), await take()], [false, []]);
await age(5); eq('4시간 넘게 처리 안 함: 관리자에게 다시', [await ping(), await take()], [true, [{ held: true, again: true, who: 'ga1+ga2', n: '32/0/0' }, { held: true, again: true, who: 'na1', n: '32/0/0' }]]);
eq('다시 보낸 뒤 바로 또 안 보냄', await ping(), false);
await age(5); r = await push(ops(32, '나중')); eq('같은 내용으로 다시 멈춰도 시간은 이어짐', [r.notify, (await take()).map(x => !!x.again)], [true, [true, true]]);
r = await push(ops(33, '나중')); await db.query("select public.xl_decide($1, false)", [await heldId()]);
eq('보내기 전에 거절하면 안 보냄', [r.notify, await ping(), await take()], [true, false, []]);
await push(ops(34, '나중')); await take(); await db.query("select public.xl_decide($1, true)", [await heldId()]);
eq('승인하면 배정된 사람에게 보통 알림', [await ping(), await take()], [true, [{ held: false, who: 'da1', n: '34/0/0' }]]);
let bad = 'X'; try { await one("select public.xl_notify_take('틀린키')"); bad = '통과'; } catch { /* 거절 */ } eq('틀린 키 거절', bad, 'X');
eq('실행 권한 유지', [await one("select has_function_privilege('anon', 'public.xl_push(text,jsonb)', 'execute')"), await one("select has_function_privilege('anon', 'public.xl_notify_take(text)', 'execute')"), await one("select has_function_privilege('anon', 'public.xl_apply(jsonb)', 'execute')")], [true, true, false]);
console.log(fail ? `\n실패 ${fail}건` : '\n모두 통과'); process.exit(fail ? 1 : 0);
