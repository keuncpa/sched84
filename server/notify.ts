// 84부 일정표 — 배정 알림 발송 함수 (Supabase Edge Function 이름: notify)
//
// 동작 1 (가입 신청 알림): 가입 신청자가 { kind: "signup" } 을 보내면 DB 함수 signup_targets 가 정한 관리자 기기로 알림 1번
// 동작 2 (배정 알림): 관리자 앱이 { event_id, user_ids, kind } 를 보내면
//   1) 호출자의 로그인 토큰 그대로 DB 함수 push_targets 를 호출 (관리자가 아니면 DB가 거부)
//   2) 해당 일정에 실제로 배정된 사람들의 기기로 웹 푸시 전송
//   3) 더 이상 유효하지 않은 기기 주소는 정리
// 동작 3 (엑셀 연동 알림): NAS 프로그램이 { kind: "xl", token } 을 보내면 일정이 바뀐 사람에게 한 통씩, 승인 대기로 멈춘 건은 관리자에게만
// 알림 문구는 DB에서 읽은 일정 정보로만 만듭니다 (호출자가 임의 문구를 보낼 수 없음).
//
// 필요한 비밀값(Edge Functions > Secrets): VAPID_PRIVATE_KEY
// 이 파일에는 비밀값이 없습니다. 아래 두 키는 공개용 키입니다.

const API_KEY = "sb_publishable_7hmSXKNz4k804uV7m4aglw_xA7oxx1A";
const VAPID_PUBLIC = "BEegkz_xfp0N5M3S1_d5oCAU0_m-GvIURsvulx4-27f3EAxWAv-cvSFb6OEp6_VwpBoahwnp5BZvVqT92WDD5ns";
const APP_URL = "https://keuncpa.github.io/sched84/";
const ALLOWED_ORIGIN = "https://keuncpa.github.io";

const cors = {
  "Access-Control-Allow-Origin": ALLOWED_ORIGIN,
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

/* ---------- base64url ---------- */
const enc = new TextEncoder();
function b64uToBytes(s) {
  const b = atob(s.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(s.length / 4) * 4, "="));
  const out = new Uint8Array(b.length);
  for (let i = 0; i < b.length; i++) out[i] = b.charCodeAt(i);
  return out;
}
function bytesToB64u(bytes) {
  let s = "";
  for (const x of new Uint8Array(bytes)) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function concat(...parts) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}

/* ---------- VAPID (RFC 8292): 발신 서버 증명 ---------- */
let vapidKeyPromise = null;
function vapidKey() {
  if (!vapidKeyPromise) {
    const pub = b64uToBytes(VAPID_PUBLIC);
    const d = (Deno.env.get("VAPID_PRIVATE_KEY") || "").trim();
    vapidKeyPromise = crypto.subtle.importKey(
      "jwk",
      { kty: "EC", crv: "P-256", d, x: bytesToB64u(pub.slice(1, 33)), y: bytesToB64u(pub.slice(33, 65)), ext: true },
      { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"],
    );
  }
  return vapidKeyPromise;
}
async function vapidHeader(endpoint) {
  const aud = new URL(endpoint).origin;
  const head = bytesToB64u(enc.encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const body = bytesToB64u(enc.encode(JSON.stringify({ aud, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: APP_URL })));
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await vapidKey(), enc.encode(`${head}.${body}`));
  return `vapid t=${head}.${body}.${bytesToB64u(sig)}, k=${VAPID_PUBLIC}`;
}

/* ---------- 본문 암호화 (RFC 8291, aes128gcm) ---------- */
async function vapidCheck() {
  const d = (Deno.env.get("VAPID_PRIVATE_KEY") || "").trim();
  if (!d) return "missing";
  try {
    const data = enc.encode("check");
    const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await vapidKey(), data);
    const pub = await crypto.subtle.importKey("raw", b64uToBytes(VAPID_PUBLIC), { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
    return (await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pub, sig, data)) ? "ok" : "mismatch";
  } catch (e) {
    return "invalid (" + d.length + " chars): " + String(e).slice(0, 80);
  }
}
async function hkdf(salt, ikm, info, len) {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, key, len * 8));
}
async function encryptPayload(text, p256dh, auth) {
  const uaPublic = b64uToBytes(p256dh);
  const authSecret = b64uToBytes(auth);
  const uaKey = await crypto.subtle.importKey("raw", uaPublic, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const local = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
  const asPublic = new Uint8Array(await crypto.subtle.exportKey("raw", local.publicKey));
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: uaKey }, local.privateKey, 256));

  const ikm = await hkdf(authSecret, shared, concat(enc.encode("WebPush: info\0"), uaPublic, asPublic), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);

  const aes = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const plain = concat(enc.encode(text), new Uint8Array([2]));          // 0x02 = 마지막 레코드 표시
  const cipher = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, aes, plain));

  const header = new Uint8Array(16 + 4 + 1 + asPublic.length);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, 4096);                       // 레코드 크기
  header[20] = asPublic.length;
  header.set(asPublic, 21);
  return concat(header, cipher);
}

async function sendPush(sub, payloadText) {
  const body = await encryptPayload(payloadText, sub.p256dh, sub.auth);
  const res = await fetch(sub.endpoint, {
    method: "POST",
    headers: {
      Authorization: await vapidHeader(sub.endpoint),
      "Content-Encoding": "aes128gcm",
      "Content-Type": "application/octet-stream",
      TTL: "86400",
      Urgency: "high",
    },
    body,
  });
  const detail = res.ok ? "" : (await res.text().catch(() => "")).slice(0, 160);
  if (!res.ok) console.log("push failed", new URL(sub.endpoint).host, res.status, detail);
  return { status: res.status, detail };
}

/* ---------- 알림 문구 ---------- */
const DOW = ["일", "월", "화", "수", "목", "금", "토"];
function md(s) {
  const [y, m, d] = s.split("-").map(Number);
  return `${m}.${d}(${DOW[new Date(Date.UTC(y, m - 1, d)).getUTCDay()]})`;
}
// 엑셀 연동 알림의 내역 줄. 요일 없이 짧게: 1.11~1.13
function sd(s) { const [, m, d] = s.split("-").map(Number); return `${m}.${d}`; }
function span(a, b) { return a === b ? sd(a) : `${sd(a)}~${sd(b)}`; }
const KIND = { a: "추가", u: "변경", d: "삭제" };
function itemLine(it) {
  const [k, name, s, e, os, oe] = it;
  return `${KIND[k] || "변경"} · ${String(name).slice(0, 40)} ${os && oe ? `${span(os, oe)} → ` : ""}${span(s, e)}`;
}
function message(ev, kind, id) {
  const period = ev.start_date === ev.end_date ? md(ev.start_date) : `${md(ev.start_date)} – ${md(ev.end_date)}`;
  return {
    title: kind === "update" ? "배정 일정이 변경되었습니다" : "새 일정이 배정되었습니다",
    body: `${ev.title} · ${period}`,
    url: APP_URL,
    tag: "ev-" + id,           // 같은 일정의 알림끼리만 서로 덮어씀
  };
}

async function rpc(name, args, authorization) {
  return fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: { apikey: API_KEY, Authorization: authorization, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function handler(req) {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method === "GET") return json({ vapid: await vapidCheck() });
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const authorization = req.headers.get("Authorization");
  if (!authorization) return json({ error: "login required" }, 401);
  if (!(Deno.env.get("VAPID_PRIVATE_KEY") || "").trim()) return json({ error: "VAPID_PRIVATE_KEY not set" }, 503);

  let input;
  try { input = await req.json(); } catch (_e) { return json({ error: "bad json" }, 400); }
  // 가입 신청 알림: 신청자 본인이 호출. 누구에게 보낼지·이름·한 번만 보내기는 모두 DB(signup_targets)가 정함
  if (input.kind === "signup") {
    const t = await rpc("signup_targets", {}, authorization);
    if (!t.ok) return json({ error: "not allowed" }, t.status === 401 ? 401 : 403);
    const { name, subs } = await t.json();
    if (!name || !subs.length) return json({ sent: 0, failed: 0, devices: 0 });
    const payload = JSON.stringify({ title: "가입 신청이 들어왔습니다", body: `${name} · 설정에서 승인해 주세요`, url: APP_URL, tag: "signup-" + Date.now() });
    const results = await Promise.all(subs.map((s) => sendPush(s, payload).catch((e) => { console.log("push error", String(e)); return { status: 0, detail: "" }; })));
    const sent = results.filter((r) => r.status >= 200 && r.status < 300).length;
    return json({ sent, failed: results.length - sent, devices: subs.length });
  }

  // 엑셀 연동 알림: NAS 프로그램이 연결 키로 호출. 누구에게 몇 건인지는 DB(xl_notify_take)가 정하고, 한 사람에게 한 통만 보냄
  if (input.kind === "xl") {
    const token = typeof input.token === "string" ? input.token : "";
    const t = await rpc("xl_notify_take", { p_token: token }, authorization);
    if (!t.ok) return json({ error: "not allowed" }, 403);
    const people = await t.json();
    const stamp = Date.now();
    const jobs = [];
    for (const u of people) {
      const parts = [];
      if (u.a) parts.push(`추가 ${u.a}`);
      if (u.u) parts.push(`변경 ${u.u}`);
      if (u.d) parts.push(`삭제 ${u.d}`);
      const total = u.a + u.u + u.d;
      // 내역: 내 일정은 일정 이름·기간 네 줄까지, 승인 대기는 거래처별 건수. (예전 기록에는 내역이 없어 건수만 나감)
      const items = Array.isArray(u.items) ? u.items : [];
      const lines = items.slice(0, total > 5 ? 4 : 5).map(itemLine);
      if (lines.length && total > lines.length) lines.push(`외 ${total - lines.length}건`);
      const groups = Array.isArray(u.groups) ? u.groups : [];
      const gline = groups.map(([n, c]) => `${String(n).slice(0, 20)} ${c}`).join(" · ") + (u.gn > groups.length ? ` 외 ${u.gn - groups.length}곳` : "");
      // held: 한 번에 많이 바뀌어 승인 대기로 멈춘 건 — 관리자에게만 옴(받는 사람은 DB 가 정함)
      const payload = JSON.stringify(u.held
        ? { title: `엑셀 일정 ${total}건이 ${u.again ? "아직 " : ""}승인 대기 중입니다`, body: parts.join(" · ") + " · 설정에서 확인해 주세요" + (groups.length ? "\n" + gline : ""), url: APP_URL, tag: "xl-held" }
        : { title: `내 일정 ${total}건이 추가·변경되었습니다`, body: lines.length ? lines.join("\n") : parts.join(" · "), url: APP_URL, tag: "xl-" + stamp });
      for (const s of u.subs) jobs.push(sendPush(s, payload).then((r) => ({ ...r, endpoint: s.endpoint })).catch((e) => { console.log("push error", String(e)); return { status: 0, detail: "", endpoint: s.endpoint }; }));
    }
    const results = await Promise.all(jobs);
    const gone = results.filter((r) => r.status === 404 || r.status === 410).map((r) => r.endpoint);
    if (gone.length) await rpc("xl_notify_prune", { p_token: token, p_endpoints: gone }, authorization).catch(() => {});
    const sent = results.filter((r) => r.status >= 200 && r.status < 300).length;
    return json({ people: people.length, sent, failed: results.length - sent, devices: results.length });
  }

  const users = Array.isArray(input.user_ids) ? input.user_ids.filter((u) => UUID.test(u)).slice(0, 100) : [];
  const kind = input.kind === "update" ? "update" : "assign";
  if (!UUID.test(input.event_id || "") || !users.length) return json({ error: "bad request" }, 400);

  const t = await rpc("push_targets", { p_event: input.event_id, p_users: users }, authorization);
  if (!t.ok) return json({ error: "not allowed" }, t.status === 401 ? 401 : 403);
  const { event, subs } = await t.json();
  if (!event || !subs.length) return json({ sent: 0, failed: 0, devices: 0 });

  const payload = JSON.stringify(message(event, kind, input.event_id));
  const results = await Promise.all(subs.map((s) => sendPush(s, payload).catch((e) => { console.log("push error", String(e)); return { status: 0, detail: String(e).slice(0, 160) }; })));
  const gone = subs.filter((_s, i) => results[i].status === 404 || results[i].status === 410).map((s) => s.endpoint);
  if (gone.length) await rpc("push_prune", { p_endpoints: gone }, authorization).catch(() => {});
  const sent = results.filter((r) => r.status >= 200 && r.status < 300).length;
  return json({ sent, failed: results.length - sent, devices: subs.length, errors: results.filter((r) => r.status < 200 || r.status >= 300).map((r) => r.status + " " + r.detail) });
}

Deno.serve(handler);
