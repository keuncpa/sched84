// v17(거래처 정보) DB 검증: 주소 고치기, 파일 올리기·보기·지우기 권한.
// 실행: node dev/tests/t_v17_clientfiles.mjs <저장소 폴더>   (준비는 t_v16_notify.mjs 와 같음)
import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const repo = process.argv[2];
const db = new PGlite();
for (const f of ['dev/tests/mock_auth.sql', 'schema.sql', ...Array.from({length: 16} /* v2..v17 */, (_, i) => `schema_v${i + 2}.sql`)]) await db.exec(fs.readFileSync(repo + '/' + f, 'utf8'));
await db.exec(fs.readFileSync(repo + '/schema_v17.sql', 'utf8'));   // 두 번 돌려도 되는지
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
// who 로 로그인한 것처럼 실행. 막히면 'X', 되면 바뀐 줄 수
const as = async (who, sql, p) => {
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [who ? ids[who] : '']); await db.exec('set role ' + (who ? 'authenticated' : 'anon'));
  try { const r = await db.query(sql, p); return r.rows.length || r.affectedRows || 0; } catch (e) { return 'X'; } finally { await db.exec('reset role'); }
};
const rows = async (who, sql, p) => { await db.query("select set_config('request.jwt.claim.sub', $1, false)", [ids[who]]); await db.exec('set role authenticated'); try { return (await db.query(sql, p)).rows.length; } finally { await db.exec('reset role'); } };

eq('주소: 일반 팀원이 고침', await as('나', "select public.client_set_address($1, '  서울시 어딘가 1  ')", [kid]), 1);
eq('주소: 앞뒤 공백 정리', await one("select address from public.clients where id = $1", [kid]), '서울시 어딘가 1');
eq('주소: 미승인은 못 고침', await as('라', "select public.client_set_address($1, 'x')", [kid]), 'X');
eq('주소: 로그인 안 하면 못 고침', await as(null, "select public.client_set_address($1, 'x')", [kid]), 'X');
eq('주소: 200자 넘으면 거절', await as('나', "select public.client_set_address($1, repeat('가', 201))", [kid]), 'X');
eq('거래처 이름은 여전히 관리자만', await as('나', "update public.clients set name = '바꿈' where id = $1", [kid]), 0);

const ins = (who, k, path, by) => as(who, "insert into public.client_files (client_id, kind, path, label, created_by) values ($1, 'card', $2, '담당', $3)", [k, path, ids[by || who]]);
eq('파일: 팀원이 올림', await ins('나', kid, kid + '/aaaa.jpg'), 1);
eq('파일: 미승인은 못 올림', await ins('라', kid, kid + '/bbbb.jpg'), 'X');
eq('파일: 남의 이름으로 못 올림', await ins('나', kid, kid + '/cccc.jpg', '다'), 'X');
eq('파일: 다른 거래처 폴더 경로는 거절', await ins('나', kid, kid2 + '/dddd.jpg'), 'X');
eq('파일: 종류는 card·biz 만', await as('나', "insert into public.client_files (client_id, kind, path) values ($1, 'etc', $2)", [kid, kid + '/eeee.jpg']), 'X');
eq('파일: 팀원이 봄', await rows('다', "select 1 from public.client_files"), 1);
eq('파일: 미승인은 못 봄', await rows('라', "select 1 from public.client_files"), 0);
eq('파일: 남이 올린 것은 못 지움', await as('다', "delete from public.client_files"), 0);
eq('파일: 남이 올린 것 이름 못 고침', await as('다', "update public.client_files set label = 'x'"), 0);
eq('파일: 올린 사람이 이름 고침', await as('나', "update public.client_files set label = '김담당'"), 1);
eq('파일: 관리자는 지움', await as('가', "delete from public.client_files"), 1);
await ins('나', kid, kid + '/ffff.jpg');
eq('파일: 올린 사람이 지움', await as('나', "delete from public.client_files"), 1);
await ins('나', kid2, kid2 + '/gggg.jpg'); await db.query("delete from public.clients where id = $1", [kid2]);
eq('거래처를 지우면 파일 기록도 사라짐', await one("select count(*)::int from public.client_files"), 0);

const up = (who, name, bucket = 'client-files') => as(who, "insert into storage.objects (bucket_id, name) values ($1, $2)", [bucket, name]);
eq('보관함: 비공개·5MB', (await db.query("select public, file_size_limit from storage.buckets where id = 'client-files'")).rows[0], { public: false, file_size_limit: 5242880 });
eq('보관함: 팀원이 올림', await up('나', kid + '/aaaa.jpg'), 1);
eq('보관함: 미승인은 못 올림', await up('라', kid + '/bbbb.jpg'), 'X');
eq('보관함: 팀원이 봄', await rows('다', "select 1 from storage.objects"), 1);
eq('보관함: 미승인은 못 봄', await rows('라', "select 1 from storage.objects"), 0);
eq('보관함: 남의 것은 못 지움', await as('다', "delete from storage.objects"), 0);
eq('보관함: 올린 사람이 지움', await as('나', "delete from storage.objects"), 1);
await up('나', kid + '/hhhh.jpg');
eq('보관함: 관리자가 지움', await as('가', "delete from storage.objects"), 1);
console.log(fail ? `\n실패 ${fail}건` : '\n모두 통과'); process.exit(fail ? 1 : 0);
