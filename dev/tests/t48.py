import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    pg = await (await b.new_context(viewport={'width':360,'height':800}, device_scale_factor=2)).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
    await pg.click('.tabs button:nth-child(4)'); await pg.wait_for_selector('#members .mrow')
    rows = lambda: pg.evaluate("[...document.querySelectorAll('#members .mrow')].map(x=>x.innerText.replace(/\\n+/g,' ')+' h'+x.offsetHeight)")
    print('줄:', await rows()); await pg.locator('#members').screenshot(path='s64_members.png')
    await pg.click('button[aria-label="김회계 관리"]'); await pg.wait_for_selector('.mmenu'); print('메뉴:', await pg.evaluate("[...document.querySelectorAll('.ov .btn')].map(x=>x.innerText)")); await pg.screenshot(path='s65_menu.png')
    await pg.keyboard.press('Escape'); await pg.wait_for_timeout(250); print('Esc 후 창', await pg.locator('.ov').count(), '김회계 줄', [r for r in await rows() if '김회계' in r])
    await pg.click('button[aria-label="김회계 관리"]'); await pg.click('.mmenu button:has-text("관리자 지정")'); await pg.wait_for_timeout(500); print('지정 후', [r for r in await rows() if '김회계' in r])
    await pg.click('button[aria-label="김회계 관리"]'); await pg.wait_for_selector('.mmenu'); print('관리자 메뉴:', await pg.evaluate("[...document.querySelectorAll('.mmenu .btn')].map(x=>x.innerText)")); await pg.click('.mmenu button:has-text("관리자 해제")'); await pg.wait_for_timeout(500)
    await pg.click('button[aria-label="박결산 관리"]'); await pg.click('.mmenu button:has-text("퇴사 처리")'); await pg.wait_for_timeout(400); print('확인창:', (await pg.locator('#cf').inner_text())[:60].replace('\n',' / '))
    await pg.locator('#cf .btn:not(.ghost)').click(); await pg.wait_for_timeout(600); print('퇴사 후:', await rows(), '| 퇴사자', await pg.evaluate("document.querySelector('#leftbox')?.innerText.replace(/\\n+/g,' ').slice(0,60)"), errs)
    await b.close()
asyncio.run(main())
