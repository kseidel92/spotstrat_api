#!/usr/bin/env node
/** Smoke test de auth em produção (não consome códigos reais). */
const API = process.env.API_URL || 'https://www.spotstrat.com/v1';

async function json(method, path, body, headers = {}) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: { 'content-type': 'application/json', ...headers },
    body: body != null ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => ({}));
  return { status: res.status, data, headers: res.headers };
}

const tag = `smoke-${Date.now()}@spotstrat.invalid`;
const password = 'SmokeTest1!';

async function main() {
  const checks = [];
  const ok = (name, pass, detail = '') => {
    checks.push({ name, pass, detail });
    console.log(pass ? '✓' : '✗', name, detail || '');
  };

  const reg = await json('POST', '/auth/register', {
    name: 'Smoke',
    email: tag,
    password,
    passwordConfirm: password,
    locale: 'pt-BR',
  });
  ok('register', reg.status === 201, `status=${reg.status}`);
  ok('no otp in response', reg.data?.verification?.emailCode == null, reg.data?.verification?.emailCode || 'hidden');
  ok('verification sent flag', reg.data?.verification?.sent === true || reg.data?.verification?.sent === false, `sent=${reg.data?.verification?.sent}`);

  const login = await json('POST', '/auth/login', { email: tag, password, remember: false });
  ok('login unverified', login.status === 200 && login.data?.accessToken, `desk=${login.data?.user?.desk}`);
  const token = login.data?.accessToken;

  const resend1 = await json('POST', '/auth/resend', { channel: 'email' }, { authorization: `Bearer ${token}` });
  ok('resend', resend1.status === 200 && !resend1.data?.code, `status=${resend1.status}`);

  const resend2 = await json('POST', '/auth/resend', { channel: 'email' }, { authorization: `Bearer ${token}` });
  ok('resend rate limit 30s', resend2.status === 429, `status=${resend2.status}`);

  const forgot1 = await json('POST', '/auth/forgot', { email: tag, locale: 'pt-BR' });
  ok('forgot', forgot1.status === 200, `status=${forgot1.status}`);

  const forgot2 = await json('POST', '/auth/forgot', { email: tag, locale: 'pt-BR' });
  ok('forgot rate limit', forgot2.status === 429, `status=${forgot2.status}`);

  const health = await json('GET', '/health');
  ok('health', health.status === 200 && health.data?.ok, '');

  const failed = checks.filter((c) => !c.pass);
  if (failed.length) {
    console.error('\nFalhou:', failed);
    process.exit(1);
  }
  console.log('\nTodos os checks passaram.');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});