# NAS 엑셀 연동 로컬 테스트

실제 NAS·운영 서버 없이 `nas/` 프로그램을 끝까지 돌려 보는 도구입니다.

준비물
- 로컬 Postgres 16: `dev/tests/mock_auth.sql` → `schema.sql` → `schema_v2.sql` … `schema_v15.sql` 순서로 적용 (스크립트는 포트 5544, 소켓 `/tmp`, DB 이름 `t3` 를 가정. 다르면 `harness.py` 의 `PSQL` 을 고침)
- 일정표 엑셀 사본과 읽기 사전(`dict.json`) — 이름이 들어 있어 저장소에는 없습니다. 비공개 폴더에서 `/tmp/xlt/folder/`, `/tmp/xlt/dict.json` 으로 복사
- 관리자 프로필 1명 이상, `xl_state.dict` 에 사전 넣기, `xl_token_new()` 로 만든 키를 `/tmp/xlt/token` 에 저장

파일
- `harness.py` — psql 로 RPC 를 부르는 가짜 Api (`TestApi`). `main.run(cfg, api, state, now=…)` 에 넘겨 씀
- `shim.py` — 127.0.0.1:8899 에서 PostgREST 흉내. `python3.8 main.py` 를 실제 urllib 경로로 돌릴 때 씀
- `t_excel_edit.py` — 엑셀 한 칸을 바꿔 그 일정만 수정되는지, 엉뚱한 엑셀을 건너뛰는지 확인

주의
- 엑셀을 openpyxl 로 저장하면 날짜 줄(수식)의 계산값이 사라져 못 읽습니다. 테스트용 수정은 xlsx 안의 XML 을 직접 고칩니다(`t_excel_edit.py` 참고).
- `nas/` 코드는 Python 3.8 에서 돌아야 합니다 (`uv python install 3.8`).
