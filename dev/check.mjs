// 올린 내용의 기계적 검사 (GitHub 자동 검사와 로컬에서 같이 씀)
//   node dev/check.mjs            문법·버전·금지 파일
//   node dev/check.mjs --smoke    위에 더해 데모 모드로 앱을 띄워 탭마다 오류가 없는지 (playwright 필요.
//                                 내려받은 브라우저가 없으면 PW_CHANNEL=chrome 또는 msedge 로 PC 에 깔린 것을 씀)
// 문제가 있으면 한 줄씩 적고 끝 코드 1.
import fs from 'fs';
import path from 'path';
import http from 'http';
import os from 'os';
import { execSync } from 'child_process';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1')), '..');
const read = f => fs.readFileSync(path.join(root, f), 'utf8');
const bad = [];
const fail = m => { bad.push(m); console.log('FAIL ' + m); if (process.env.GITHUB_ACTIONS) console.log('::error::' + m.replace(/\n/g, ' ')); };
const ok = m => console.log('OK   ' + m);

// 1. 문법
const html = read('index.html');
try {
  const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(x => x[1]);
  if (!scripts.length) throw new Error('script 없음');
  scripts.forEach(s => new Function(s)); new Function(read('sw.js')); new Function(read('config.js'));
  ok('문법');
} catch (e) { fail('문법 오류: ' + e.message); }

// 2. 버전 세 군데와 인수인계 문서
const app = (html.match(/const APP_VERSION = '([^']+)'/) || [])[1];
let ver = null; try { ver = JSON.parse(read('version.json')).v; } catch (e) { /* 아래에서 잡힘 */ }
const cache = (read('sw.js').match(/sched84-v(\d+)/) || [])[1];
const hand = read('HANDOFF.md').match(/^\| 앱 \| `([^`]+)` 배포됨 \(서비스 워커 캐시 `sched84-v(\d+)`\)/m) || [];
if (!app || !/^\d{4}-\d{2}-\d{2}\.\d+\.\d+$/.test(app)) fail('APP_VERSION 모양이 이상함: ' + app);
else if (app !== ver) fail(`APP_VERSION(${app})과 version.json(${ver})이 다름`);
else if (!cache) fail('sw.js 에 캐시 이름이 없음');
else if (hand[1] !== app || hand[2] !== cache) fail(`HANDOFF 의 버전 줄(${hand[1]}, v${hand[2]})이 앱(${app}, v${cache})과 다름`);
else ok(`버전 ${app} · 캐시 v${cache}`);

// 3. 올리면 안 되는 것
let files = [];
try { files = execSync('git -c core.quotepath=false ls-files', { cwd: root, encoding: 'utf8' }).split('\n').filter(Boolean); } catch (e) { fail('git ls-files 실패'); }
const banned = files.filter(f => /\.xlsx?$|(^|\/)dict\.json$|비공개|(^|\/)nas\/config\.json$|(^|\/)\.env|(^|\/)CLAUDE\.local\.md$/i.test(f));
if (banned.length) fail('공개 저장소에 있으면 안 되는 파일: ' + banned.join(', ')); else ok('금지 파일 없음');
const secret = files.filter(f => /\.(js|mjs|ts|html|json|md|sql|py|sh|yml|txt)$/.test(f) && fs.existsSync(path.join(root, f)) && /sb_secret_[A-Za-z0-9]{6,}|BEGIN [A-Z ]*PRIVATE KEY-----/.test(read(f)));
if (secret.length) fail('비밀 키로 보이는 글자: ' + secret.join(', ')); else ok('비밀 키 모양 없음');
if (!/SUPABASE_URL: *"https:\/\/[a-z0-9]+\.supabase\.co"/.test(read('config.js'))) fail('config.js 의 서버 주소가 비어 있거나 바뀜'); else ok('config.js');

// 4. 데모 모드로 띄워 보기
if (process.argv.includes('--smoke') && !bad.length) { try { await smoke(); } catch (e) { fail('화면 검사를 돌리지 못함: ' + String(e.message || e).split('\n')[0]); } }

console.log(bad.length ? `\n실패 ${bad.length}건` : '\n모두 통과');
process.exit(bad.length ? 1 : 0);

async function smoke() {
  const { chromium } = await import('playwright');
  // 서버 값을 비운 사본(=데모 모드)을 임시 폴더에 만들어 띄움. 저장소의 config.js 는 건드리지 않음
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sched84-'));
  for (const f of ['index.html', 'sw.js', 'version.json', 'manifest.webmanifest', 'supabase.js']) if (fs.existsSync(path.join(root, f))) fs.copyFileSync(path.join(root, f), path.join(tmp, f));
  if (fs.existsSync(path.join(root, 'icons'))) fs.cpSync(path.join(root, 'icons'), path.join(tmp, 'icons'), { recursive: true });
  fs.writeFileSync(path.join(tmp, 'config.js'), read('config.js').replace(/(SUPABASE_URL: *")[^"]*"/, '$1"').replace(/(SUPABASE_KEY: *")[^"]*"/, '$1"'));
  const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json', '.webmanifest': 'application/manifest+json', '.png': 'image/png' };
  const server = http.createServer((q, r) => {
    const f = path.join(tmp, decodeURIComponent(q.url.split('?')[0]).replace(/^\/$/, '/index.html'));
    if (!f.startsWith(tmp) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) { r.writeHead(404); return r.end(); }
    r.writeHead(200, { 'Content-Type': types[path.extname(f)] || 'application/octet-stream' }); r.end(fs.readFileSync(f));
  });
  await new Promise(res => server.listen(0, '127.0.0.1', res));
  const url = `http://127.0.0.1:${server.address().port}/index.html`;
  const browser = await chromium.launch(process.env.PW_CHANNEL ? { channel: process.env.PW_CHANNEL } : {});
  try {
    for (const [name, vp] of [['폰', { width: 390, height: 844 }], ['PC', { width: 1280, height: 800 }]]) {
      const page = await browser.newPage({ viewport: vp }); page.setDefaultTimeout(8000);
      const errs = [];
      page.on('pageerror', e => errs.push(String(e.message || e)));
      page.on('console', m => { if (m.type() === 'error' && !/favicon/.test(m.text())) errs.push(m.text()); });
      const step = async (what, fn) => { try { await fn(); } catch (e) { errs.push(`${what}: ${String(e.message || e).split('\n')[0]}`); } };
      const closeAll = async () => { for (let i = 0; i < 3 && await page.locator('#ov').count(); i++) { await page.keyboard.press('Escape'); await page.waitForTimeout(150); if (await page.locator('#ov').count()) await page.evaluate(() => { const o = document.getElementById('ov'); if (o) o.dispatchEvent(new MouseEvent('click', { bubbles: true })); }); await page.waitForTimeout(150); } };
      await step('앱 열기', async () => { await page.goto(url); await page.waitForSelector('.tabs button', { timeout: 15000 }); });
      const n = await page.locator('.tabs button').count();
      if (n < 4) errs.push(`아래 탭이 ${n}개뿐`);
      for (let i = 0; i < n; i++) {
        await step(`탭 ${i + 1}`, async () => {
          await page.locator('.tabs button').nth(i).click(); await page.waitForTimeout(500); await closeAll();
          const st = await page.evaluate(() => ({ kids: document.querySelector('main') ? document.querySelector('main').children.length : 0, wide: document.documentElement.scrollWidth > innerWidth + 1, tabs: !!document.querySelector('.tabs button') }));
          if (!st.kids) throw new Error('화면이 비어 있음');
          if (st.wide) throw new Error('화면이 옆으로 넘침');
          if (!st.tabs) throw new Error('아래 탭 바가 사라짐');
          // 화면 안의 전환 버튼(월별/목록 등)을 한 번씩 눌러 봄
          const modes = await page.locator('main .mode button:visible').count();
          for (let j = 0; j < modes; j++) { await page.locator('main .mode button:visible').nth(j).click(); await page.waitForTimeout(300); }
          // 목록의 첫 줄을 열었다 닫아 봄(일정 상세·거래처 정보)
          const item = page.locator('main button.item:visible').first();
          if (await item.count()) { await item.click(); await page.waitForTimeout(400); if (!await page.locator('.tabs button').first().isVisible()) throw new Error('상세 화면에서 아래 탭 바가 안 보임'); await closeAll(); }
        });
      }
      await step('이전·다음 달', async () => { await page.locator('.tabs button').first().click(); await page.waitForTimeout(300); for (const lb of ['다음', '이전']) { await page.locator(`.nav button[aria-label="${lb}"]`).click(); await page.waitForTimeout(300); } if (!await page.locator('.grid .cell').count()) throw new Error('달력 칸이 없음'); });
      if (errs.length) fail(`화면 검사(${name}): ` + [...new Set(errs)].slice(0, 5).join(' / ')); else ok(`화면 검사(${name}): 탭 ${n}개`);
      await page.close();
    }
  } finally { await browser.close(); server.close(); fs.rmSync(tmp, { recursive: true, force: true }); }
}
