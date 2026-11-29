import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    for W, H in ((1267, 667), (1920, 1080), (2560, 1440), (1366, 768), (1024, 700), (390, 844)):
        pg = await (await b.new_context(viewport={'width':W,'height':H})).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
        await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid'); await pg.wait_for_timeout(200)
        r = await pg.evaluate("(() => { const g=document.querySelector('.grid').getBoundingClientRect(), tb=document.querySelector('.tabs').getBoundingClientRect(), c=document.querySelector('.cell'); return {app:document.querySelector('#app').offsetWidth, gridW:Math.round(g.width), side:Math.round(g.left), cell:c.offsetHeight, gridBottom:Math.round(g.bottom), tabsTop:Math.round(tb.top), fits:g.bottom <= tb.top + 1, chips:Math.max(...[...document.querySelectorAll('.cell')].map(x=>x.querySelectorAll('.chip,.more').length)), over:[...document.querySelectorAll('.cell')].filter(x=>x.scrollHeight>x.clientHeight+1).length}; })()")
        print(W, H, r, errs)
        if W in (1267, 1920): await pg.screenshot(path=f's68_cal_{W}.png')
    await b.close()
asyncio.run(main())
