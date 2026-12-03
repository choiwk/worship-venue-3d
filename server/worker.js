// 3D 공연장 중계 서버 (Cloudflare Workers + Durable Object 1개 = 공연장 방 하나)
// 모든 접속자가 이 서버 한 곳에만 연결하고, 서버가 위치·채팅·카드 알림을 나머지에게 나눠 줌.
// 브라우저끼리 직접 연결할 때처럼 휴대폰 한 대가 49명과 각각 연결할 필요가 없어 50명도 안정적.
// 기도 내용은 이 서버를 지나가지 않음(카드 알림은 "새 카드가 생겼다"는 신호뿐).

const MAX = 50;
const ALLOWED = ['https://choiwk.github.io', 'http://localhost:8770'];   // 이 주소에서 연 페이지만 접속 허용

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (url.pathname !== '/ws') return new Response('worship venue relay', { status: 200 });
    if (req.headers.get('Upgrade') !== 'websocket') return new Response('websocket only', { status: 426 });
    if (!ALLOWED.includes(req.headers.get('Origin') || '')) return new Response('forbidden', { status: 403 });
    return env.HALL.get(env.HALL.idFromName('hall-3f')).fetch(req);
  },
};

const num = (v, lo, hi) => typeof v === 'number' && Number.isFinite(v) && v >= lo && v <= hi;
function cleanState(s) {
  if (!s || typeof s !== 'object' || !num(s.x, -2, 40) || !num(s.z, -30, 2)) return null;
  return { n: typeof s.n === 'string' ? s.n.slice(0, 12) : '', k: Number.isInteger(s.k) ? s.k : null, x: s.x, z: s.z,
           r: num(s.r, -10, 10) ? s.r : 0, m: s.m ? 1 : 0, j: num(s.j, 0, 2) ? s.j : 0 };
}
const cleanMsg = s => typeof s === 'string' ? s.replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 60) : '';

export class Hall {
  constructor(ctx) { this.ctx = ctx; }

  async fetch() {
    const pair = new WebSocketPair(), [client, server] = [pair[0], pair[1]];
    // 잠자기(hibernation) 방식: 조용할 때 서버가 쉬어도 연결은 유지됨
    this.ctx.acceptWebSocket(server);
    const live = this.ctx.getWebSockets().filter(w => w !== server);
    if (live.length >= MAX) { server.send(JSON.stringify({ t: 'full' })); server.close(1013, 'full'); return new Response(null, { status: 101, webSocket: client }); }
    const id = crypto.randomUUID().slice(0, 8);
    server.serializeAttachment({ id, s: null, ls: 0, lc: 0 });
    const peers = live.map(w => w.deserializeAttachment()).filter(a => a && a.s).map(a => ({ id: a.id, s: a.s }));
    server.send(JSON.stringify({ t: 'hello', id, peers }));
    return new Response(null, { status: 101, webSocket: client });
  }

  broadcast(from, msg) {
    const data = JSON.stringify(msg);
    for (const w of this.ctx.getWebSockets()) if (w !== from) { try { w.send(data); } catch (e) {} }
  }

  webSocketMessage(ws, raw) {
    if (typeof raw !== 'string' || raw.length > 600) return;
    let m; try { m = JSON.parse(raw); } catch (e) { return; }
    const a = ws.deserializeAttachment(), now = Date.now();
    if (!a) return;
    if (m.t === 's') {                                   // 위치: 한 사람당 초당 최대 약 12번
      const s = cleanState(m.s); if (!s || now - a.ls < 80) return;
      a.s = s; a.ls = now; ws.serializeAttachment(a);
      this.broadcast(ws, { t: 's', id: a.id, s });
    } else if (m.t === 'c') {                            // 채팅: 0.8초 간격
      const x = cleanMsg(m.x); if (!x || now - a.lc < 800) return;
      a.lc = now; ws.serializeAttachment(a);
      this.broadcast(ws, { t: 'c', id: a.id, x });
    } else if (m.t === 'k') this.broadcast(ws, { t: 'k' });   // 카드가 새로 달렸다는 신호(받은 쪽이 저장소에서 다시 읽음)
  }

  leave(ws) { const a = ws.deserializeAttachment(); if (a) this.broadcast(ws, { t: 'l', id: a.id }); }
  webSocketClose(ws, code) { this.leave(ws); try { ws.close(code === 1005 ? 1000 : code, 'bye'); } catch (e) {} }
  webSocketError(ws) { this.leave(ws); }
}
