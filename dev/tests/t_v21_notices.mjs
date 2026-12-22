// v21(내 일정 알림함) DB 검증: 누가 받는지, 본인만 보는지, 읽음 처리, 엑셀 연동 기록에서 자동으로 남는지.
// 실행: node dev/tests/t_v21_notices.mjs <저장소 폴더>   (준비는 t_v16_notify.mjs 와 같음)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({ length: 20 } /* v2..v21 */, (_, i) => `schema_v${i + 2}.sql`)]) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
await db.exec(fs.readFileSync(repo + '/schema_v21.sql', 'utf8'));   // 두 번 돌려도 되는지
let fail = 0;
const eq = (name, got, want) => { const a = JSON.stringify(got), b = JSON.stringify(want); if (a === b) console.log('OK  ', name); else { fail++; console.log('FAIL', name, '\n   got ', a, '\n   want', b); } };
const one = async (s, p) => Object.values((await db.query(s, p)).rows[0])[0];
const ids = {};
for (const [n, ok, adm] of [['가', true, true], ['나', true, false], ['다', true, false], ['라', false, false]]) {
  const id = await one("insert into auth.users (raw_user_meta_data) values ($1) returning id", [JSON.stringify({ name: n })]);
  await db.query("insert into public.profiles (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [id, n]);
  await db.query("update public.profiles set approved = $2, pending = false, is_admin = $3 where id = $1", [id, ok, adm]); ids[n] = id;
}
const as = async (who, sql, p) => {
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [who ? ids[who] : '']); await db.exec('set role ' + (who ? 'authenticated' : 'anon'));
  try { const r = await db.query(sql, p); return r.rows; } catch (e) { return 'X'; } finally { await db.exec('reset role'); }
};
const mine = async who => { const r = await as(who, "select kind, label, s::text, e::text, os::text, oe::text from public.notices where read_at is null order by id"); return r === 'X' ? r : r.map(x => [x.kind, x.label, x.s, x.e, x.os, x.oe].filter(v => v !== null).join(' ')); };
const post = async (who, ev, users, kind) => { const r = await as(who, "select public.notice_post($1, $2, $3) as n", [ev, users.map(u => ids[u]), kind]); return r === 'X' ? r : r[0].n; };

const kid = await one("insert into public.clients (name) values ('갑') returning id");
const ev = await one("insert into public.events (owner_id, type, title, start_date, end_date, client_id) values ($1, 'field', '중간감사', '2027-01-11', '2027-01-15', $2) returning id", [ids['가'], kid]);
await db.query("insert into public.event_members (event_id, user_id) values ($1, $2), ($1, $3)", [ev, ids['가'], ids['나']]);
await db.query("insert into public.event_members (event_id, user_id, start_date, end_date) values ($1, $2, '2027-01-13', '2027-01-14')", [ev, ids['다']]);

eq('일반 팀원은 못 남김', await post('나', ev, ['다'], 'assign'), 'X');
eq('로그인 안 하면 못 남김', await post(null, ev, ['다'], 'assign'), 'X');
eq('종류가 이상하면 거절', await post('가', ev, ['나'], 'x'), 'X');
eq('배정: 배정된 사람에게만, 본인·배정 안 된 사람·미승인은 빼고', await post('가', ev, ['가', '나', '다', '라'], 'assign'), 2);
eq('나: 일정 기간 그대로', await mine('나'), ['a 갑 중간감사 2027-01-11 2027-01-15']);
eq('다: 본인 투입 기간으로', await mine('다'), ['a 갑 중간감사 2027-01-13 2027-01-14']);
eq('가(저장한 본인)에게는 없음', await mine('가'), []);
eq('미승인은 아무것도 못 봄', await mine('라'), []);
eq('로그인 안 하면 못 봄', await mine(null), 'X');
eq('변경', [await post('가', ev, ['나'], 'update'), await mine('나')], [1, ['a 갑 중간감사 2027-01-11 2027-01-15', 'u 갑 중간감사 2027-01-11 2027-01-15']]);
eq('빠짐: 아직 배정돼 있으면 안 남김', await post('가', ev, ['나'], 'remove'), 0);
await db.query("delete from public.event_members where event_id = $1 and user_id = $2", [ev, ids['나']]);
eq('빠짐: 배정에서 빠진 사람에게 삭제로', [await post('가', ev, ['나'], 'remove'), (await mine('나')).at(-1)], [1, 'd 갑 중간감사 2027-01-11 2027-01-15']);
eq('없는 일정이면 0', await post('가', '00000000-0000-0000-0000-000000000000', ['나'], 'assign'), 0);
eq('직접 넣기·고치기·지우기는 막힘', [await as('나', "insert into public.notices (user_id, kind, label) values ($1, 'a', 'x')", [ids['나']]), await as('나', "update public.notices set read_at = now()"), await as('나', "delete from public.notices")], ['X', 'X', 'X']);
eq('남의 알림은 안 보임', (await as('다', "select 1 from public.notices")).length, 1);
await as('나', "select public.notices_read()");
eq('읽음 처리: 내 것만', [await mine('나'), (await mine('다')).length, await one("select count(*)::int from public.notices where user_id = $1", [ids['나']])], [[], 1, 3]);
eq('로그인 안 하면 읽음 처리 못 함', await as(null, "select public.notices_read()"), 'X');

// 엑셀 연동 기록 → 알림함
const nt = { [ids['나']]: { a: 1, u: 1, d: 0, items: [['a', '갑 기말감사', '2027-02-01', '2027-02-05'], ['u', '을', '2027-02-08', '2027-02-09', '2027-02-08', '2027-02-10']] }, [ids['라']]: { a: 1, u: 0, d: 0, items: [['a', '갑', '2027-02-01', '2027-02-01']] }, '00000000-0000-0000-0000-000000000000': { a: 1, u: 0, d: 0, items: [['a', '갑', '2027-02-01', '2027-02-01']] } };
const lg = await one("insert into public.xl_log (file, status, summary, ops, notify) values ('f', 'ok', '{}', '[]', $1) returning id", [JSON.stringify(nt)]);
eq('엑셀 반영: 내역대로 남음 (미승인·없는 사람은 빼고)', [await mine('나'), await one("select count(*)::int from public.notices where created_at > now() - interval '1 minute' and event_id is null")], [['a 갑 기말감사 2027-02-01 2027-02-05', 'u 을 2027-02-08 2027-02-09 2027-02-08 2027-02-10'], 2]);
await db.query("update public.xl_log set notified_at = now() where id = $1", [lg]);
await db.query("update public.xl_log set notify = notify where id = $1", [lg]);
eq('기록을 다시 건드려도 또 남지 않음', (await mine('나')).length, 2);
const lg2 = await one("insert into public.xl_log (file, status, summary, ops) values ('f', 'held', '{}', '[]') returning id");
eq('승인 대기(내역 없음)는 안 남김', (await mine('나')).length, 2);
await db.query("update public.xl_log set status = 'applied', notify = $2 where id = $1", [lg2, JSON.stringify({ [ids['나']]: { a: 0, u: 0, d: 1, items: [['d', '병', '2027-03-01', '2027-03-02']] } })]);
eq('승인해서 반영되면 그때 남음', (await mine('나')).at(-1), 'd 병 2027-03-01 2027-03-02');
// 여덟 건 넘게도 남는지 (v19 는 여덟 건까지)
let p = null; for (let i = 0; i < 35; i++) p = await one("select public.xl_note($1, 'k', 'a', $2)", [p && JSON.stringify(p), JSON.stringify(['a', 'n' + i, '2027-01-01', '2027-01-01'])]);
eq('한 번에 서른 건까지 내역, 건수는 그대로', [p.k.items.length, p.k.a], [30, 35]);
// 오래된 것 정리
await db.query("update public.notices set created_at = now() - interval '61 days' where user_id = $1", [ids['다']]);
await db.query("insert into public.event_members (event_id, user_id) values ($1, $2)", [ev, ids['나']]); await post('가', ev, ['나'], 'assign');
eq('60일 지난 것은 지워짐', await one("select count(*)::int from public.notices where user_id = $1", [ids['다']]), 0);
await db.query("delete from public.events where id = $1", [ev]);
eq('일정을 영구 삭제해도 알림은 남고 연결만 끊김', await one("select count(*)::int from public.notices where user_id = $1 and label = '갑 중간감사' and event_id is null", [ids['나']]), 4);
await db.query("delete from public.profiles where id = $1", [ids["나"]]);
eq('사람을 지우면 알림도 사라짐', await one("select count(*)::int from public.notices where user_id = $1", [ids['나']]), 0);
console.log(fail ? `\n실패 ${fail}건` : '\n모두 통과'); process.exit(fail ? 1 : 0);
