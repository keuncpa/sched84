import asyncio
from playwright.async_api import async_playwright
async def main():
  async with async_playwright() as p:
    b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
    for W, H in ((390, 844), (1366, 768)):
        ctx = await b.new_context(viewport={'width':W,'height':H}); pg = await ctx.new_page(); errs=[]; pg.on('pageerror', lambda e: errs.append(str(e)))
        await pg.goto('http://localhost:8771/index.html'); await pg.wait_for_selector('.grid')
        await pg.keyboard.press('4') if W > 1000 else await pg.click('.tabs button:nth-child(4)')
        await pg.wait_for_selector('#xlcard'); await pg.wait_for_timeout(200)
        t = await pg.inner_text('#xlcard'); print(W, '카드:', ' / '.join(x for x in t.split('\n') if x.strip())[:520])
        await pg.locator('#xlcard').scroll_into_view_if_needed(); await pg.screenshot(path=f's69_xl_{W}.png')
        # 승인 대기 내용 보기 → 반영
        await pg.click('#xlheld .btn'); await pg.wait_for_selector('.ov .sheet h3'); await pg.wait_for_timeout(150)
        print('  승인 창:', (await pg.inner_text('.ov .sheet'))[:300].replace('\n',' | ')); await pg.screenshot(path=f's69_held_{W}.png')
        await pg.click('.ov .sheet .btns .btn:not(.ghost)'); await pg.wait_for_selector('#cf'); await pg.click('#cf .btns .btn:not(.ghost)'); await pg.wait_for_timeout(400)
        print('  승인 후 대기 표시:', await pg.locator('#xlheld').count(), '| 상태:', (await pg.inner_text('#xlcard')).split('\n')[5][:40])
        # 확인 필요 정하기
        await pg.click('#xlrev button.item'); await pg.wait_for_selector('.ov .sheet select'); await pg.screenshot(path=f's69_rev_{W}.png')
        await pg.click('.ov .sheet .btns .btn:not(.ghost)'); await pg.wait_for_timeout(200); print('  빈 저장 막힘:', await pg.locator('.ov .sheet select').count() == 1)
        opt = await pg.eval_on_selector('.ov .sheet select', 's => s.options[1].value'); await pg.select_option('.ov .sheet select', opt)
        await pg.click('text=+ 거래처 추가'); print('  거래처 줄:', await pg.locator('.ov .sheet select').count())
        await pg.click('.ov .sheet .btns .btn:not(.ghost)'); await pg.wait_for_timeout(400); print('  저장 후 확인 필요:', await pg.locator('#xlrev').count())
        # 스위치, 연결 키
        await pg.click('#xldry'); await pg.wait_for_timeout(400); print('  시범 모드 끔:', not await pg.is_checked('#xldry'))
        await pg.click('text=NAS 연결 키 만들기'); await pg.wait_for_selector('#cf'); await pg.click('#cf .btns .btn:not(.ghost)'); await pg.wait_for_selector('.ov textarea')
        print('  키 길이:', len(await pg.input_value('.ov textarea'))); await pg.screenshot(path=f's69_key_{W}.png'); await pg.keyboard.press('Escape'); await pg.wait_for_timeout(200)
        print('  Esc 로 닫힘:', await pg.locator('.ov textarea').count() == 0, '| 버튼:', await pg.locator('text=연결 키 다시 만들기').count())
        # 기록 열기
        await pg.click('#xllog button.item >> nth=1'); await pg.wait_for_selector('.ov .sheet h3'); print('  기록:', (await pg.inner_text('.ov .sheet'))[:120].replace('\n',' | '))
        print('  오류:', errs); await ctx.close()
    await b.close()
asyncio.run(main())
