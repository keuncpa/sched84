import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    pg = await (await b.new_context(viewport={'width':1440,'height':900})).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
    st = lambda: pg.evaluate("({view:document.body.dataset.view, title:document.querySelector('header').innerText.split('\\n').filter(x=>/월|\\d/.test(x))[0], day:document.querySelector('.dnav h3')?.innerText||null, app:document.querySelector('#app').offsetWidth, cell:document.querySelector('.cell')?.offsetHeight||null, scroll:document.documentElement.scrollHeight-innerHeight})")
    print('처음', await st()); await pg.screenshot(path='s61_pc_cal.png')
    await pg.keyboard.press('ArrowRight'); await pg.wait_for_timeout(300); print('→', (await st())['title'])
    await pg.keyboard.press('ArrowLeft'); await pg.keyboard.press('ArrowLeft'); await pg.wait_for_timeout(300); print('←←', (await st())['title'])
    await pg.keyboard.press('ArrowRight'); await pg.wait_for_timeout(300)
    await pg.click('.cell.today'); await pg.wait_for_selector('.dnav'); d0=(await st())['day']; await pg.keyboard.press('ArrowRight'); await pg.wait_for_timeout(200); d1=(await st())['day']; await pg.keyboard.press('ArrowLeft'); await pg.keyboard.press('ArrowLeft'); await pg.wait_for_timeout(200); print('그날 창', d0, '→', d1, '←←', (await st())['day'], '달', (await st())['title'])
    await pg.keyboard.press('Escape'); await pg.wait_for_timeout(200); print('Esc 후 창', (await st())['day'])
    seq=[]
    for k in ('Control+Tab','Control+Tab','Control+Tab','Control+Tab','Control+Shift+Tab','2','4','1'):
        await pg.keyboard.press(k); await pg.wait_for_timeout(200); seq.append(k+'='+(await st())['view'])
    print(seq)
    await pg.keyboard.press('2'); await pg.wait_for_timeout(300); print('팀', await st()); await pg.screenshot(path='s62_pc_team.png')
    await pg.keyboard.press('ArrowRight'); await pg.wait_for_timeout(300); print('팀 →', (await st())['title'])
    # 입력 중에는 단축키 무시
    await pg.keyboard.press('1'); await pg.click('.fab'); await pg.wait_for_selector('.sheet form'); await pg.locator('.sheet input[type=text]').first.fill('12'); await pg.keyboard.press('ArrowLeft'); await pg.keyboard.type('3'); await pg.wait_for_timeout(200)
    print('입력 중', await pg.locator('.sheet input[type=text]').first.input_value(), (await st())['view'], '폼', await pg.locator('.sheet form').count(), errs)
    await b.close()
asyncio.run(main())
