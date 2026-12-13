// 로그인.
//   1) 앱·웹이 구글 로그인으로 받은 "ID 토큰"(구글이 서명한 신분증)을 서버에 보낸다.
//   2) 서버는 구글의 공개 키로 서명을 확인하고, 이 서비스용으로 발급된 것인지(aud) 본다.
//   3) 맞으면 서버가 자기 서명으로 "세션 토큰"을 내준다. 그 뒤 요청에는 이 토큰만 쓴다.
// 서버는 비밀번호를 받지도 저장하지도 않는다.
import { SignJWT, jwtVerify, createRemoteJWKSet } from 'jose';
import { randomBytes } from 'node:crypto';

const GOOGLE_JWKS_URL = 'https://www.googleapis.com/oauth2/v3/certs';
const GOOGLE_ISSUERS = ['https://accounts.google.com', 'accounts.google.com'];

export class Auth {
  /**
   * @param {object} o
   * @param {string} o.secret           세션 토큰 서명에 쓰는 비밀값(32자 이상)
   * @param {string[]} o.googleClientIds 이 서비스의 구글 OAuth 클라이언트 ID들
   * @param {Function} [o.verifyGoogle]  테스트에서 구글 확인을 바꿔 끼울 때
   */
  constructor({ secret, googleClientIds = [], verifyGoogle, sessionDays = 30, renewAfterSeconds = 86400 }) {
    if (!secret || secret.length < 32) throw new Error('SESSION_SECRET은 32자 이상이어야 합니다.');
    this.key = new TextEncoder().encode(secret);
    this.googleClientIds = googleClientIds;
    this.sessionDays = sessionDays;
    this.renewAfterSeconds = renewAfterSeconds;
    this.jwks = null;
    this.verifyGoogle = verifyGoogle ?? ((idToken) => this.#verifyGoogle(idToken));
    this.tickets = new Map(); // WebSocket 입장권: 값 → { userId, expires }
  }

  async #verifyGoogle(idToken) {
    if (this.googleClientIds.length === 0) throw new Error('GOOGLE_CLIENT_IDS가 설정되지 않았습니다.');
    this.jwks ??= createRemoteJWKSet(new URL(GOOGLE_JWKS_URL));
    const { payload } = await jwtVerify(idToken, this.jwks, {
      issuer: GOOGLE_ISSUERS,
      audience: this.googleClientIds,
    });
    // 구글이 "이 이메일은 본인 것이 확인됐다"고 한 경우에만 이메일을 받는다.
    // 공유는 이메일로 사람을 구분하므로, 확인되지 않은 이메일을 믿으면 남의 이메일을 내세워 초대받은 노트를 볼 수 있다
    const email = payload.email_verified === true || payload.email_verified === 'true' ? String(payload.email ?? '') : '';
    return { sub: payload.sub, email, name: payload.name ?? '', picture: payload.picture ?? '' };
  }

  /** 세션 토큰 만들기 */
  async issue(userId) {
    return new SignJWT({})
      .setProtectedHeader({ alg: 'HS256' })
      .setSubject(String(userId))
      .setIssuedAt()
      .setExpirationTime(`${this.sessionDays}d`)
      .sign(this.key);
  }

  /** 세션 토큰 확인. 맞으면 사용자 번호, 아니면 null */
  async check(token) {
    return (await this.inspect(token))?.id ?? null;
  }

  /** 세션 토큰 확인. 맞으면 { id: 사용자 번호, iat: 만든 때(초) }, 아니면 null */
  async inspect(token) {
    if (!token) return null;
    try {
      const { payload } = await jwtVerify(token, this.key, { algorithms: ['HS256'] });
      const id = Number(payload.sub);
      return Number.isInteger(id) ? { id, iat: Number(payload.iat ?? 0) } : null;
    } catch {
      return null;
    }
  }

  /**
   * 오래 쓰는 사람이 30일마다 다시 로그인하지 않게, 만든 지 하루가 넘은 토큰은 새것으로 바꿔 준다.
   * 앱과 웹은 연결할 때마다 이것을 받으므로, 한 달 안에 한 번이라도 쓰면 로그인이 이어진다.
   * 바꿀 필요가 없거나 토큰이 틀리면 null.
   */
  async renew(token) {
    try {
      const { payload } = await jwtVerify(token, this.key, { algorithms: ['HS256'] });
      const age = Date.now() / 1000 - (payload.iat ?? 0);
      if (age < this.renewAfterSeconds) return null;
      return this.issue(Number(payload.sub));
    } catch {
      return null;
    }
  }

  /**
   * WebSocket 입장권. 브라우저는 WebSocket에 토큰 머리글을 붙일 수 없어서 주소에 넣어야 하는데,
   * 주소는 기록에 남는다. 그래서 30초 동안 한 번만 쓸 수 있는 입장권을 따로 내준다.
   */
  ticket(userId) {
    const now = Date.now();
    for (const [k, v] of this.tickets) if (v.expires < now) this.tickets.delete(k);
    const value = randomBytes(24).toString('base64url');
    this.tickets.set(value, { userId, expires: now + 30_000 });
    return value;
  }

  useTicket(value) {
    const t = this.tickets.get(value);
    if (!t) return null;
    this.tickets.delete(value); // 한 번 쓰면 끝
    return t.expires >= Date.now() ? t.userId : null;
  }
}
