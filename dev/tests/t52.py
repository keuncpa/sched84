import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    ctx = await b.new_context(viewport={'width':390,'height':844}, has_touch=True, is_mobile=True, device_scale_factor=2)
    pg = await ctx.new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    cdp = await ctx.new_cdp_session(pg)
    async def swipe(x1, y1, x2, y2):
        await cdp.send('Input.dispatchTouchEvent', {'type':'touchStart','touchPoints':[{'x':x1,'y':y1}]})
        for i in range(1,6): await cdp.send('Input.dispatchTouchEvent', {'type':'touchMove','touchPoints':[{'x':x1+(x2-x1)*i/5,'y':y1+(y2-y1)*i/5}]})
        await cdp.send('Input.dispatchTouchEvent', {'type':'touchEnd','touchPoints':[]}); await pg.wait_for_timeout(350)
    st = lambda: pg.evaluate("({ov:document.querySelectorAll('.ov').length, day:!!document.querySelector('.dnav'), detail:!!document.querySelector('.dtitle'), form:!!document.querySelector('.sheet form'), month:document.querySelector('header').innerText.replace(/\\n/g,' ').slice(0,40)})")
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid'); m0 = (await st())['month']
    cells = pg.locator('.cell:not(.out)'); n = await cells.count()
    for i in range(n):
        if await cells.nth(i).locator('.chip').count(): await cells.nth(i).tap(); break
    await pg.wait_for_selector('.dnav'); await pg.locator('.ov .item').first.tap(); await pg.wait_for_selector('.dtitle')
    await swipe(200, 400, 330, 405); print('가운데서 밀기(무시):', await st())
    await swipe(8, 400, 60, 520); print('끝에서 세로로(무시):', (await st())['detail'])
    await swipe(8, 400, 180, 410); print('왼쪽 끝→오른쪽:', await st())
    await swipe(8, 400, 180, 410); a = await st(); print('한 번 더:', a, '| 달 그대로', a['month'] == m0)
    await pg.locator('.fab').tap(); await pg.wait_for_selector('.sheet form'); await swipe(8, 300, 200, 305); print('입력 창(무시):', (await st())['form'], errs)
    await b.close()
asyncio.run(main())
