import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    pg = await (await b.new_context(viewport={'width':1440,'height':900})).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
    st = lambda: pg.evaluate("({ov:document.querySelectorAll('.ov').length, day:!!document.querySelector('.dnav'), detail:!!document.querySelector('.dtitle'), form:!!document.querySelector('.sheet form')})")
    cells = pg.locator('.cell:not(.out)'); n = await cells.count()
    for i in range(n):
        if await cells.nth(i).locator('.chip').count(): await cells.nth(i).click(); break
    await pg.wait_for_selector('.dnav'); await pg.locator('.ov .item').first.click(); await pg.wait_for_selector('.dtitle'); print('상세', await st())
    await pg.keyboard.press('Escape'); await pg.wait_for_timeout(250); print('Esc1 → 그날 목록', await st())
    await pg.keyboard.press('Escape'); await pg.wait_for_timeout(250); print('Esc2 → 닫힘', await st())
    # 내 일정에서 바로 연 상세(뒤로 없음)
    await pg.keyboard.press('3'); await pg.wait_for_timeout(300)
    if await pg.locator('main .item').count():
        await pg.locator('main .item').first.click(); await pg.wait_for_selector('.dtitle'); await pg.keyboard.press('Escape'); await pg.wait_for_timeout(250); print('내 일정 상세 Esc', await st())
    # 폼: 입력 칸에서 Esc 는 칸만 빠져나오고, 한 번 더 누르면 닫힘
    await pg.keyboard.press('1'); await pg.click('.fab'); await pg.wait_for_selector('.sheet form'); await pg.locator('.sheet input[type=text]').first.fill('abc'); await pg.keyboard.press('Escape'); await pg.wait_for_timeout(200); a = await st(); await pg.keyboard.press('Escape'); await pg.wait_for_timeout(250); print('폼 Esc1', a['form'], 'Esc2', (await st())['form'])
    # 삭제 확인 창: Esc = 아니오 (일정은 그대로)
    for i in range(n):
        if await cells.nth(i).locator('.chip').count(): await cells.nth(i).click(); break
    await pg.wait_for_selector('.dnav'); await pg.locator('.ov .item').first.click(); await pg.wait_for_selector('.dtitle')
    cnt = lambda: pg.evaluate("(JSON.parse(localStorage.getItem('sched84-demo')||'{\"events\":[]}').events||[]).filter(e=>!e.deleted_at).length")
    c0 = await cnt(); await pg.locator('.ov button:has-text("삭제")').first.click(); await pg.wait_for_timeout(250); a = await st(); await pg.keyboard.press('Escape'); await pg.wait_for_timeout(250); print('확인창 떠 있음', a['ov'], '→ Esc 후', await st(), '건수', c0, await cnt(), errs)
    await b.close()
asyncio.run(main())
