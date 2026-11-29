import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    ctx = await b.new_context(viewport={'width':390,'height':844}); errs=[]
    async def openset():
        pg = await ctx.new_page(); pg.on('pageerror', lambda e: errs.append(str(e)))
        await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid'); await pg.click('.tabs button:nth-child(4)'); await pg.wait_for_selector('#members .mrow'); return pg
    rows = lambda pg: pg.evaluate("[...document.querySelectorAll('#members .mrow')].map(x=>x.innerText.replace(/\\n+/g,' ')).filter(x=>x.includes('최신입'))")
    A = await openset(); B = await openset()
    print('A', await rows(A), 'B', await rows(B))
    await A.click('#members button:has-text("승인")'); await A.wait_for_timeout(500); print('A 승인 후', await rows(A), '창', await A.locator('.ov').count())
    await B.click('#members button:has-text("승인")'); await B.wait_for_timeout(500); print('B 팝업:', (await B.locator('#nt').inner_text()).replace('\n',' / ')); await B.screenshot(path='s66_already.png')
    await B.click('#nt .btn:not(.ghost)'); await B.wait_for_timeout(500); print('B 확인 후', await rows(B), '창', await B.locator('.ov').count(), errs)
    await b.close()
asyncio.run(main())
