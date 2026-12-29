// v22 DB 검증: 작성자의 참여자 지정, 거래처 없는 개인 일정은 작성자만 조회.
// 실행: node dev/tests/t_v22_assign_private.mjs <저장소 폴더>   (준비는 t_v16_notify.mjs 와 같음)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({ length: 21 } /* v2..v22 */, (_, i) => `schema_v${i + 2}.sql`)]) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
await db.exec(fs.readFileSync(repo + '/schema_v22.sql', 'utf8'));   // 두 번 돌려도 되는지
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
const kid = await one("insert into public.clients (name) values ('갑') returning id");
const mk = async (who, type, title, client, extra = {}) => one(
  "insert into public.events (owner_id, type, title, start_date, end_date, client_id, source, xl_sig) values ($1, $2, $3, '2027-01-11', '2027-01-15', $4, $5, $6) returning id",
  [ids[who], type, title, client ? kid : null, extra.source || null, extra.xl ? '{}' : null]);
const sees = async who => { const r = await as(who, "select title from public.events order by title"); return r === 'X' ? r : r.map(x => x.title).join(' '); };
const add = async (who, ev, u) => { const r = await as(who, "insert into public.event_members (event_id, user_id) values ($1, $2) returning user_id", [ev, ids[u]]); return r === 'X' ? 'X' : r.length; };
const del = async (who, ev, u) => { const r = await as(who, "delete from public.event_members where event_id = $1 and user_id = $2 returning user_id", [ev, ids[u]]); return r === 'X' ? 'X' : r.length; };
const members = async ev => (await db.query("select p.name from public.event_members m join public.profiles p on p.id = m.user_id where m.event_id = $1 order by p.name", [ev])).rows.map(x => x.name).join('');

// --- 조회 범위
const e = {
  거래처: await mk('나', 'field', '1거래처', true),
  개인: await mk('나', 'field', '2개인', false),
  마감개인: await mk('나', 'deadline', '3마감개인', false),
  휴가: await mk('나', 'leave', '4휴가', false),
  공통: await mk('나', 'dept', '5공통', false),
  엑셀: await mk('나', 'field', '6엑셀', false, { xl: true }),
  옮긴것: await mk('나', 'field', '7옮긴것', false, { source: 'excel-2026' }),
  관리자개인: await mk('가', 'field', '8관리자개인', false),
};
eq('작성자는 자기 일정을 모두 봄', await sees('나'), '1거래처 2개인 3마감개인 4휴가 5공통 6엑셀 7옮긴것');
eq('다른 팀원: 거래처 없는 개인 일정은 안 보임', await sees('다'), '1거래처 4휴가 5공통 6엑셀 7옮긴것');
eq('관리자도 남의 개인 일정은 못 봄(자기 것은 봄)', await sees('가'), '1거래처 4휴가 5공통 6엑셀 7옮긴것 8관리자개인');
eq('미승인은 아무것도 못 봄', await sees('라'), '');
eq('로그인 안 하면 못 봄', await sees(null), 'X');
eq('남의 개인 일정은 번호를 알아도 못 읽음', (await as('다', "select 1 from public.events where id = $1", [e.개인])).length, 0);
eq('남의 개인 일정은 못 고침', (await as('다', "update public.events set title = 'x' where id = $1 returning id", [e.개인])).length, 0);
eq('작성자는 개인 일정을 고칠 수 있음', (await as('나', "update public.events set memo = 'm' where id = $1 returning id", [e.개인])).length, 1);
eq('새 개인 일정 넣기(넣고 바로 읽기)', (await as('다', "insert into public.events (owner_id, type, title, start_date, end_date) values ($1, 'field', '9다개인', '2027-01-11', '2027-01-11') returning id", [ids['다']])).length, 1);
eq('넣은 사람만 봄', [(await sees('다')).includes('9다개인'), (await sees('나')).includes('9다개인')], [true, false]);

// --- 참여자 지정
eq('작성자가 자기 거래처 일정에 참여자 넣기', [await add('나', e.거래처, '나'), await add('나', e.거래처, '다'), await members(e.거래처)], [1, 1, '나다']);
eq('미승인 사람은 못 넣음', await add('나', e.거래처, '라'), 'X');
eq('남의 일정에는 못 넣음', await add('다', e.거래처, '가'), 'X');
eq('거래처 없는 자기 일정에는 못 넣음', await add('나', e.개인, '다'), 'X');
eq('관리자는 어디든 넣음(종전대로)', [await add('가', e.개인, '다'), await members(e.개인)], [1, '다']);
eq('참여자가 생기면 그 일정은 모두에게 보임', (await sees('다')).includes('2개인'), true);
eq('작성자가 역할·기간 고치기', (await as('나', "update public.event_members set role = '인차지', start_date = '2027-01-12' where event_id = $1 and user_id = $2 returning role", [e.거래처, ids['다']])).length, 1);
eq('남은 역할을 못 고침', (await as('다', "update public.event_members set role = 'x' where event_id = $1 returning role", [e.거래처])).length, 0);
eq('남은 참여자를 못 뺌', [await del('다', e.거래처, '나'), await members(e.거래처)], [0, '나다']);
eq('거래처 없는 자기 일정의 참여자는 작성자가 못 뺌(관리자가 넣은 것)', await del('나', e.개인, '다'), 0);
eq('관리자가 빼면 다시 작성자만 봄', [await del('가', e.개인, '다'), (await sees('다')).includes('2개인')], [1, false]);

// --- 배정 알림
const post = async (who, ev, users, kind) => { const r = await as(who, "select public.notice_post($1, $2, $3) as n", [ev, users.map(u => ids[u]), kind]); return r === 'X' ? r : r[0].n; };
const inbox = async who => (await as(who, "select kind || ' ' || label as x from public.notices where read_at is null order by id")).map(x => x.x);
eq('작성자가 알림함에 남김: 본인 빼고 배정된 사람에게', [await post('나', e.거래처, ['나', '다'], 'assign'), await inbox('다'), await inbox('나')], [1, ['a 갑 1거래처'], []]);
eq('남의 일정으로는 못 남김', await post('다', e.거래처, ['나'], 'assign'), 'X');
eq('거래처 없는 자기 일정으로는 못 남김', await post('나', e.개인, ['다'], 'assign'), 'X');
eq('관리자는 종전대로', await post('가', e.거래처, ['다'], 'update'), 1);
eq('작성자가 뺀 뒤 삭제 알림', [await del('나', e.거래처, '다'), await post('나', e.거래처, ['다'], 'remove'), (await inbox('다')).at(-1)], [1, 1, 'd 갑 1거래처']);
const pt = async (who, ev) => { const r = await as(who, "select public.push_targets($1, $2) as j", [ev, [ids['나'], ids['다']]]); return r === 'X' ? r : r[0].j.event && r[0].j.event.title; };
eq('폰 알림 대상 조회: 작성자·관리자는 되고 남은 안 됨', [await pt('나', e.거래처), await pt('가', e.거래처), await pt('다', e.거래처), await pt('나', e.개인), await pt(null, e.거래처)], ['갑 1거래처', '갑 1거래처', 'X', 'X', 'X']);
eq('없는 일정: 관리자는 빈 결과, 팀원은 거절', [await pt('가', '00000000-0000-0000-0000-000000000000'), await pt('나', '00000000-0000-0000-0000-000000000000')], [null, 'X']);

// --- 그대로여야 하는 것
await db.query("update public.events set deleted_at = now() where id = $1", [e.거래처]);
eq('휴지통에 간 일정에는 작성자가 참여자를 못 넣음', await add('나', e.거래처, '다'), 'X');
eq('휴지통: 작성자가 자기 개인 일정을 보냄', await as('나', "select public.trash_event($1)", [e.마감개인]) !== 'X', true);
eq('휴지통 목록: 관리자에게 남의 개인 일정은 안 보임', (await as('가', "select title from public.events where deleted_at is not null order by title")).map(x => x.title).join(' '), '1거래처');
eq('함수는 로그인 안 하면 못 부름', await as(null, "select public.event_can_assign($1)", [e.거래처]), 'X');
eq('정책 수', (await db.query("select tablename, count(*)::int n from pg_policies where schemaname = 'public' and tablename in ('events', 'event_members') group by 1 order by 1")).rows.map(r => r.tablename + ' ' + r.n), ['event_members 4', 'events 4']);

console.log(fail ? `\n실패 ${fail}건` : '\n모두 통과');
process.exit(fail ? 1 : 0);
