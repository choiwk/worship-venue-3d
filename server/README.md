# 중계 서버 (최대 50명 동시 접속)

모든 접속자가 이 서버 한 곳에 연결하고, 서버가 위치·채팅·카드 알림을 나머지 사람에게 전달합니다.
Cloudflare Workers 무료 요금제로 돌아갑니다. 기도 내용은 이 서버를 거치지 않습니다.

## 처음 한 번 올리기

1. https://dash.cloudflare.com 에서 무료 가입
2. 터미널에서:
   ```
   cd ~/Documents/GitHub/worship-venue-3d/server
   npx wrangler login      # 브라우저가 열리면 Allow
   npx wrangler deploy     # 끝에 https://worship-venue-relay.<내이름>.workers.dev 주소가 나옴
   ```
3. `index.html`의 `RELAY_URL`에 `wss://worship-venue-relay.<내이름>.workers.dev/ws` 를 넣고 GitHub에 올리기

`RELAY_URL`이 비어 있으면 예전처럼 브라우저끼리 직접 연결합니다(소수 인원용).

## 고칠 때
- 정원: `worker.js`의 `MAX` (그리고 `index.html`의 `MAX_USERS`)
- 접속을 허용할 사이트 주소: `worker.js`의 `ALLOWED`
- 고친 뒤 다시 `npx wrangler deploy`
