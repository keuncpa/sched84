#!/usr/bin/env bash
# 84부 일정표 배포 — 푸시는 이 스크립트로만 한다 (두 PC 에서 고쳐도 꼬이지 않게).
#
#   bash dev/deploy.sh "무엇을 왜 바꿨는지 한 줄"          앱을 고쳤을 때 (버전을 자동으로 올림)
#   bash dev/deploy.sh --docs "무엇을 왜 바꿨는지 한 줄"   문서·SQL 만 고쳤을 때 (버전 그대로)
#   bash dev/deploy.sh --undo                              마지막 앱 배포를 취소 (취소한 내용을 새 버전으로 올림. 기록은 지우지 않음)
#
# 하는 일: 고친 것을 커밋 → 최신 받아 그 위에 올림 → 검사 → 버전 세 군데와 HANDOFF 버전 줄 올림 → 푸시 → 반영 확인.
# 최신과 같은 부분이 겹치면 아무것도 올리지 않고 멈춘다(끝 코드 2). 그때는 한쪽을 골라 덮지 말고 사람에게 보여 준다.
# 강제 푸시는 하지 않는다.
set -u
cd "$(dirname "$0")/.."
say() { printf '%s\n' "$*"; }
die() { say "멈춤: $*"; exit 1; }

DOCS=0; [ "${1:-}" = "--docs" ] && { DOCS=1; shift; }
UNDO=0; [ "${1:-}" = "--undo" ] && { UNDO=1; shift; }
MSG="${1:-}"; [ -n "$MSG" ] || [ "$UNDO" = 1 ] || die '커밋 메시지를 적어 주세요. 예: bash dev/deploy.sh "달력 칩 색 수정"'
REMOTE="${DEPLOY_REMOTE:-origin}"
CHECK_URL="${DEPLOY_CHECK_URL:-https://keuncpa.github.io/sched84/version.json}"

[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || die "main 브랜치에서만 배포합니다."
[ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] && die "끝나지 않은 rebase 가 있습니다. 먼저 정리하세요."

# 0. 되돌리기: 앱 파일을 마지막으로 바꾼 배포 하나를 취소한 상태로 만들어 두고, 아래 순서 그대로 새 버전으로 올림
#    (DB 변경과 그사이 사람들이 넣은 데이터는 되돌아가지 않음. 한 번 더 실행하면 그 앞 배포가 아니라 방금 취소를 다시 취소함)
if [ "$UNDO" = 1 ]; then
  [ -z "$(git status --porcelain)" ] || die "고치던 것이 남아 있습니다. 되돌리기는 깨끗한 상태에서만 합니다(먼저 배포하거나 치워 두세요)."
  git fetch -q "$REMOTE" main || die "최신을 받지 못했습니다(네트워크·권한 확인)."
  [ "$(git rev-list --count "$REMOTE/main..HEAD")" = 0 ] || die "아직 올리지 않은 내 커밋이 있습니다. 먼저 배포하세요."
  git merge -q --ff-only "$REMOTE/main" || die "최신으로 맞추지 못했습니다."
  X=$(git log -1 --format=%H -- index.html sw.js config.js manifest.json)
  [ -n "$X" ] && git rev-parse -q --verify "$X^" >/dev/null || die "되돌릴 배포를 찾지 못했습니다."
  say "되돌릴 배포: $(git log -1 --format='%h %an %ad  %s' --date=format:'%m/%d %H:%M' "$X")"
  git revert --no-commit "$X" >/dev/null 2>&1 || true
  git checkout -q HEAD -- HANDOFF.md 2>/dev/null || true      # 문서는 그대로 둠(버전 줄은 아래에서 새로 적힘)
  if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
    FILES=$(git diff --name-only --diff-filter=U | tr '\n' ' '); git revert --abort 2>/dev/null || git reset -q --hard HEAD
    say "멈춤: 그 배포 뒤에 같은 부분이 또 바뀌어 자동으로 되돌릴 수 없습니다. 아무것도 올리지 않았습니다. 겹친 파일: $FILES"; exit 2
  fi
  [ -n "$MSG" ] || MSG="되돌림: $(git log -1 --format=%s "$X")"
fi

# 1. 올리면 안 되는 것
git add -A
BAD=$(git -c core.quotepath=false diff --cached --name-only | grep -Ei '\.xlsx?$|(^|/)dict\.json$|비공개|(^|/)nas/config\.json$|(^|/)\.env' || true)
[ -z "$BAD" ] || { git reset -q; die "공개 저장소에 올리면 안 되는 파일이 섞였습니다:
$BAD"; }
if git diff --cached -U0 | grep -E '^\+' | grep -Eq 'sb_secret_[A-Za-z0-9]{6,}|BEGIN [A-Z ]*PRIVATE KEY'; then git reset -q; die "비밀 키로 보이는 글자가 들어 있습니다."; fi
grep -Eq 'SUPABASE_URL: *"https://[a-z0-9]+\.supabase\.co"' config.js || { git reset -q; die "config.js 의 서버 주소가 비어 있거나 바뀌었습니다(데모용으로 비운 사본을 넣지 않았는지 확인)."; }

# 2. 커밋 (고친 것이 없고 아직 안 올린 커밋도 없으면 할 일 없음)
if ! git diff --cached --quiet; then git commit -q -m "$MSG" || die "커밋 실패"; fi
rm -f .git/REVERT_HEAD
git fetch -q "$REMOTE" main || die "최신을 받지 못했습니다(네트워크·권한 확인)."
[ "$(git rev-list --count "$REMOTE/main..HEAD")" -gt 0 ] || { say "올릴 것이 없습니다."; exit 0; }

# 3. 최신 위에 올림. 겹치면 되돌리고 멈춤
if ! git rebase -q "$REMOTE/main" >/dev/null 2>&1; then
  FILES=$(git diff --name-only --diff-filter=U | tr '\n' ' ')
  git rebase --abort
  say "멈춤: 다른 PC 에서 먼저 올린 수정과 같은 부분이 겹칩니다. 아무것도 올리지 않았습니다."
  say "  겹친 파일: $FILES"
  say "  상대가 올린 것:"; git log --format='    %h %an %ad  %s' --date=format:'%m/%d %H:%M' "HEAD..$REMOTE/main"
  say "  내 수정은 커밋으로 그대로 남아 있습니다. 어느 쪽으로 할지 사람에게 물어보세요."
  exit 2
fi

# 4. 앱이 바뀌었으면 버전을 올림
CHANGED=$(git diff --name-only "$REMOTE/main..HEAD")
APP=0; say "$CHANGED" | grep -Eq '^(index\.html|sw\.js|config\.js|manifest\.json|icons?/)' && APP=1
if [ "$APP" = 1 ] && [ "$DOCS" = 1 ]; then die "앱 파일이 바뀌었습니다. --docs 없이 실행하세요."; fi
if [ "$APP" = 1 ]; then
  OLD=$(git show "$REMOTE/main:version.json" | grep -o '[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\.[0-9]*\.[0-9]*')
  OLDC=$(git show "$REMOTE/main:sw.js" | grep -o 'sched84-v[0-9]*' | head -1 | grep -o '[0-9]*$')
  [ -n "$OLD" ] && [ -n "$OLDC" ] || die "지금 버전을 읽지 못했습니다."
  TODAY=$(date -u -d '+9 hours' +%Y-%m-%d)          # 한국 날짜
  NTH=1; [ "${OLD%%.*}" = "$TODAY" ] && NTH=$(( $(say "$OLD" | cut -d. -f2) + 1 ))
  NEW="$TODAY.$NTH.$(git rev-list --count HEAD)"     # 끝 숫자 = 이 배포 커밋이 몇 번째 커밋인지
  NEWC=$(( OLDC + 1 ))
  sed -i "s/const APP_VERSION = '[^']*'/const APP_VERSION = '$NEW'/" index.html
  printf '{"v":"%s"}\n' "$NEW" > version.json
  sed -i "s/sched84-v[0-9]*/sched84-v$NEWC/" sw.js
  sed -i "s/^| 앱 | \`[^\`]*\` 배포됨 (서비스 워커 캐시 \`sched84-v[0-9]*\`)/| 앱 | \`$NEW\` 배포됨 (서비스 워커 캐시 \`sched84-v$NEWC\`)/; s/몇 번째 커밋인지([0-9]*)/몇 번째 커밋인지($(git rev-list --count HEAD))/; s/캐시 이름은 \`sched84-v[0-9]*\`\./캐시 이름은 \`sched84-v$(( NEWC + 1 ))\`./" HANDOFF.md
  # 검사: 세 군데가 맞는지, 스크립트가 문법 오류 없이 읽히는지
  grep -q "const APP_VERSION = '$NEW'" index.html && grep -q "\"$NEW\"" version.json && grep -q "sched84-v$NEWC'" sw.js || die "버전 세 군데가 맞지 않습니다."
  if command -v node >/dev/null 2>&1; then
    node -e "const s=require('fs').readFileSync('index.html','utf8');const m=[...s.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(x=>x[1]);if(!m.length)throw new Error('script 없음');m.forEach(x=>new Function(x));new Function(require('fs').readFileSync('sw.js','utf8'))" 2>/dev/null || { git checkout -q -- index.html version.json sw.js HANDOFF.md; die "index.html 이나 sw.js 에 문법 오류가 있습니다. 올리지 않았습니다."; }
  else say "(node 가 없어 문법 검사는 건너뜀)"; fi
  PRE=$(git rev-parse HEAD)
  git add index.html version.json sw.js HANDOFF.md && git commit -q --amend --no-edit || die "버전 커밋 실패"   # 아직 안 올린 내 커밋에 버전을 합침
fi

# 5. 푸시 (강제 없음)
if ! git push -q "$REMOTE" main 2>/dev/null; then
  [ "$APP" = 1 ] && git reset -q --hard "$PRE"     # 올린 버전 숫자만 되돌림(내 수정 커밋은 그대로)
  say "멈춤: 그 사이 다른 PC 에서 또 올렸거나 푸시 권한이 없습니다. 같은 명령을 한 번 더 실행하세요."; exit 3
fi
[ "$(git rev-parse HEAD)" = "$(git ls-remote "$REMOTE" refs/heads/main | cut -f1)" ] || die "푸시는 됐는데 원격과 로컬이 다릅니다. 확인하세요."
[ "$APP" = 1 ] || { say "올렸습니다 (문서만, 버전 그대로). $(git rev-parse --short HEAD)"; exit 0; }

# 6. 반영 확인 (보통 1분 안팎)
if [ "$CHECK_URL" != "skip" ]; then
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    curl -s "$CHECK_URL?c=$RANDOM$i" | grep -q "$NEW" && { say "배포 끝: $NEW (캐시 sched84-v$NEWC)"; exit 0; }
    sleep 15
  done
  say "푸시는 됐지만 3분 안에 새 버전이 뜨지 않았습니다: $NEW — 잠시 뒤 $CHECK_URL 을 확인하세요."; exit 4
fi
say "배포 끝(반영 확인 생략): $NEW (캐시 sched84-v$NEWC)"
