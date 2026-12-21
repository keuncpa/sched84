// v20(거래처 담당자) DB 검증: 보기·추가·고치기·지우기 권한.
// 실행: node dev/tests/t_v20_contacts.mjs <저장소 폴더>   (준비는 t_v16_notify.mjs 와 같음)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({ length: 19 } /* v2..v20 */, (_, i) => `schema_v${i + 2}.sql`)]) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
await db.exec(fs.readFileSync(repo + '/schema_v20.sql', 'utf8'));   // 두 번 돌려도 되는지
let fail = 0;
const eq = (name, got, want) => { const a = JSON.stringify(got), b = JSON.stringify(want); if (a === b) console.log('OK  ', name); else { fail++; console.log('FAIL', name, '\n   got ', a, '\n   want', b); } };
const one = async (s, p) => Object.values((await db.query(s, p)).rows[0])[0];
const ids = {};
for (const [n, ok, adm] of [['가', true, true], ['나', true, false], ['다', true, false], ['라', false, false]]) {
  const id = await one("insert into auth.users (raw_user_meta_data) values ($1) returning id", [JSON.stringify({ name: n })]);
  await db.query("insert into public.profiles (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [id, n]);
  await db.query("update public.profiles set approved = $2, pending = false, is_admin = $3 where id = $1", [id, ok, adm]); ids[n] = id;
}
const kid = await one("insert into public.clients (name) values ('갑') returning id"), kid2 = await one("insert into public.clients (name) values ('을') returning id");
const as = async (who, sql, p) => {
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [who ? ids[who] : '']); await db.exec('set role ' + (who ? 'authenticated' : 'anon'));
  try { const r = await db.query(sql, p); return r.rows.length || r.affectedRows || 0; } catch (e) { return 'X'; } finally { await db.exec('reset role'); }
};
const ins = (who, k, name, by) => as(who, "insert into public.client_contacts (client_id, name, title, mobile, created_by) values ($1, $2, '과장', '010-0000-0000', $3) returning id", [k, name, ids[by || who]]);

eq('팀원이 추가', await ins('나', kid, '홍'), 1);
eq('앱처럼 넣은 사람을 안 적어도 본인으로 들어감', [await as('나', "insert into public.client_contacts (client_id, name) values ($1, '무') returning id", [kid]), await one("select created_by = $1 from public.client_contacts where name = '무'", [ids['나']])], [1, true]);
eq('미승인은 못 넣음', await ins('라', kid, '김'), 'X');
eq('로그인 안 하면 못 넣음', await as(null, "insert into public.client_contacts (client_id, name) values ($1, '김')", [kid]), 'X');
eq('남의 이름으로 못 넣음', await ins('나', kid, '김', '다'), 'X');
eq('이름이 비면 거절', await ins('나', kid, '  '), 'X');
eq('이메일 80자 넘으면 거절', await as('나', "insert into public.client_contacts (client_id, name, email) values ($1, '김', repeat('a', 81))", [kid]), 'X');
eq('팀원이 봄', await as('다', "select 1 from public.client_contacts"), 2);
eq('미승인은 못 봄', await as('라', "select 1 from public.client_contacts"), 0);
eq('로그인 안 하면 못 봄', await as(null, "select 1 from public.client_contacts"), 'X');
eq('남이 넣은 것도 고침', await as('다', "update public.client_contacts set title = '차장', phone = '02-000-0000' where name = '홍'"), 1);
eq('미승인은 못 고침', await as('라', "update public.client_contacts set title = 'x'"), 0);
await as('다', "update public.client_contacts set client_id = $1, created_by = $2 where name = '홍'", [kid2, ids['다']]);
eq('고쳐도 거래처·넣은 사람은 그대로', (await db.query("select client_id, created_by, title from public.client_contacts where name = '홍'")).rows[0], { client_id: kid, created_by: ids['나'], title: '차장' });
eq('남이 넣은 것은 못 지움', await as('다', "delete from public.client_contacts"), 0);
eq('넣은 사람이 지움', await as('나', "delete from public.client_contacts where name = '무'"), 1);
eq('관리자는 지움', await as('가', "delete from public.client_contacts"), 1);
// SQL 편집기에서 한꺼번에 넣은 줄(넣은 사람 없음)
await db.query("insert into public.client_contacts (client_id, name, created_by) values ($1, '일괄', null)", [kid]);
eq('한꺼번에 넣은 줄: 팀원이 보고 고침', [await as('다', "select 1 from public.client_contacts"), await as('다', "update public.client_contacts set dept = '재무팀'")], [1, 1]);
eq('한꺼번에 넣은 줄: 일반 팀원은 못 지움, 관리자는 지움', [await as('다', "delete from public.client_contacts"), await as('가', "delete from public.client_contacts")], [0, 1]);
await ins('나', kid2, '박'); await db.query("delete from public.clients where id = $1", [kid2]);
eq('거래처를 지우면 담당자도 사라짐', await one("select count(*)::int from public.client_contacts"), 0);
console.log(fail ? `\n실패 ${fail}건` : '\n모두 통과'); process.exit(fail ? 1 : 0);
