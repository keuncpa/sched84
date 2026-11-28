import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    pg = await (await b.new_context(viewport={'width':390,'height':844}, device_scale_factor=2)).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
    await pg.click('.tabs button:nth-child(4)'); await pg.wait_for_selector('#members .ordpair'); await pg.locator('#members .ord:not([disabled]) >> nth=0').click(); await pg.wait_for_timeout(300)
    # 미가입 '홍길동'(일정 1건, 순서 15) + 이미 승인·관리자인 가입 계정 '홍길동'(맨 뒤)
    await pg.evaluate("""() => { const d = JSON.parse(localStorage.getItem('sched84-demo')); const e = d.events.find(x => x.members && x.members.length);
      d.profiles.push({ id: 'ph1', name: '홍길동', title: '', approved: true, is_admin: false, left_at: null, sort: 15, pending: true, hidden: false });
      d.profiles.push({ id: 'real1', name: '홍길동', title: '', approved: true, is_admin: true, left_at: null, sort: 990, pending: false, hidden: false });
      e.members.push('ph1'); window.__eid = e.id; localStorage.setItem('sched84-demo', JSON.stringify(d)); localStorage.setItem('t-eid', e.id); }""")
    await pg.reload(); await pg.wait_for_selector('.grid'); await pg.click('.tabs button:nth-child(4)'); await pg.wait_for_selector('#members')
    rows = lambda: pg.evaluate("[...document.querySelectorAll('#members .item')].map(r=>r.innerText.replace(/\\n+/g,' '))")
    print('전:', await rows()); await pg.screenshot(path='s60_link.png')
    await pg.click('button[aria-label="홍길동 가입 계정과 연결"]'); await pg.wait_for_timeout(300); print('확인창:', (await pg.locator('.ov').last.inner_text())[:160].replace('\n',' / '))
    await pg.locator('.ov .btn:not(.ghost)').last.click(); await pg.wait_for_timeout(700)
    print('후:', await rows())
    print(await pg.evaluate("(() => { const d = JSON.parse(localStorage.getItem('sched84-demo')); const e = d.events.find(x => x.id === localStorage.getItem('t-eid')); return [d.profiles.filter(p=>p.name==='홍길동').map(p=>[p.id,p.sort,p.pending,p.is_admin]), e.members.filter(m=>m==='ph1'||m==='real1')]; })()"), errs)
    await b.close()
asyncio.run(main())
