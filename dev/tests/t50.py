import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    pg = await (await b.new_context(viewport={'width':1280,'height':800})).new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.route('**/version.json*', lambda r: r.fulfill(status=200, content_type='application/json', body='{"v":"SAME"}') if False else r.continue_())
    # 1) 처음에는 같은 버전인 척(3초 뒤 자동 확인이 바로 새로고침하지 않게) → 나중에 새 버전으로 바꿈
    ver = {'v': None}
    async def handler(route):
        if ver['v'] is None: await route.fulfill(status=404, body='')
        else: await route.fulfill(status=200, content_type='application/json', body='{"v":"%s"}' % ver['v'])
    await pg.unroute('**/version.json*'); await pg.route('**/version.json*', handler)
    await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
    await pg.keyboard.press('2'); await pg.wait_for_timeout(300); await pg.keyboard.press('ArrowRight'); await pg.wait_for_timeout(300)
    wk = await pg.evaluate("document.querySelector('header').innerText.replace(/\\n/g,' ')")
    # 창이 떠 있을 때는 기다림
    await pg.wait_for_timeout(19000); ver["v"] = "NEW1"
    await pg.click('.fab'); await pg.wait_for_selector('.sheet form'); await pg.wait_for_timeout(800); print('창 떠 있을 때 URL', pg.url, '폼', await pg.locator('.sheet form').count())
    await pg.locator('.sheet input[type=text]').first.fill('쓰던 내용'); await pg.wait_for_timeout(500); print('입력 중 URL', pg.url, await pg.locator('.sheet input[type=text]').first.input_value())
    await pg.keyboard.press('Escape'); await pg.keyboard.press('Escape'); await pg.wait_for_timeout(300); print('창 닫은 직후 URL', pg.url)
    await pg.mouse.click(640, 400); await pg.wait_for_load_state('load'); await pg.wait_for_selector('.tabs'); await pg.wait_for_timeout(600)
    print('다음 클릭 후 URL', pg.url, '| 보던 화면 유지:', await pg.evaluate("document.body.dataset.view"), wk == await pg.evaluate("document.querySelector('header').innerText.replace(/\\n/g,' ')"))
    await pg.mouse.click(640, 400); await pg.wait_for_timeout(800); print('또 눌러도 다시 안 돎:', pg.url, errs)
    await b.close()
asyncio.run(main())
