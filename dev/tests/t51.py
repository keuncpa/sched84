import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    pg = await (await b.new_context(viewport={'width':390,'height':844}, device_scale_factor=2)).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
    await pg.click('.tabs button:nth-child(4)'); await pg.wait_for_selector('#kbox .item'); name = (await pg.locator('#kbox .item .tt').first.inner_text()).strip()
    await pg.locator('#kbox .item').first.click(); await pg.wait_for_selector('.mmenu'); print('메뉴:', name, await pg.evaluate("[...document.querySelectorAll('.ov .btn')].map(x=>x.innerText)")); await pg.screenshot(path='s67_client_menu.png')
    await pg.click('.mmenu button:has-text("일정 등록")'); await pg.wait_for_selector('.sheet form')
    print('폼 거래처:', await pg.evaluate("(() => { const s=document.querySelector('.sheet select.inp'); return s.options[s.selectedIndex].text })()"), '| 라벨', await pg.evaluate("[...document.querySelectorAll('.sheet form > label')].map(l=>l.innerText).slice(0,4)"))
    await pg.locator('.sheet input[type=text]').first.fill('테스트업무'); await pg.click('.sheet button[type=submit]'); await pg.wait_for_timeout(700)
    print('저장됨:', await pg.evaluate("JSON.parse(localStorage.getItem('sched84-demo')).events.filter(e=>e.title==='테스트업무').map(e=>[e.client_id,e.start_date])"), '화면', await pg.evaluate("document.body.dataset.view"), '창', await pg.locator('.ov').count())
    await pg.locator('#kbox .item').first.click(); await pg.click('.mmenu button:has-text("거래처 수정")'); await pg.wait_for_timeout(300); print('수정 창:', (await pg.locator('.ov').last.inner_text())[:40].replace('\n',' / '), errs)
    await b.close()
asyncio.run(main())
