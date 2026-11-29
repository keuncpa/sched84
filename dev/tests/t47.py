import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    for W, fs in ((360, 0), (320, 0), (360, 19), (412, 0), (1280, 0)):
        pg = await (await b.new_context(viewport={'width':W,'height':800}, device_scale_factor=2)).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
        await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
        if fs: await pg.add_style_tag(content=f'body{{font-size:{fs}px}} .item .tt{{font-size:{fs+2}px!important}} .btn.sm{{font-size:{fs-3}px!important}}')
        await pg.click('.tabs button:nth-child(4)'); await pg.wait_for_selector('#members .mrow')
        r = await pg.evaluate("[...document.querySelectorAll('#members .mrow')].map(x=>{const t=x.querySelector('.tt'), n=t.firstChild; const rg=document.createRange(); rg.selectNodeContents(t); const lines=new Set([...rg.getClientRects()].map(q=>Math.round(q.top/8))).size; return t.innerText.replace(/\\n/g,' ')+':h'+Math.round(x.offsetHeight)+(x.scrollWidth>x.clientWidth?' OVERFLOW':'')+(t.offsetHeight>34?' TALLNAME':'')})")
        print(W, fs, r, errs); await pg.locator('#members').screenshot(path=f's63_members_{W}_{fs}.png')
    await b.close()
asyncio.run(main())
