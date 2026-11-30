#!/usr/bin/env node
/**
 * Limpa dados de app (usuários, estratégias, alarmes, etc.). Mantém schema.
 * Recria usuário guest técnico para o desk WebSocket.
 */
import { createRequire } from 'module';

const require = createRequire(import.meta.url);
require('dotenv').config({ path: new URL('../.env', import.meta.url).pathname });
const { pool } = require('../src/db');

const GUEST_EMAIL = 'kseidel.si@gmail.com';

const WIPE = `
TRUNCATE TABLE
  alarm_hits,
  alarms,
  trades,
  positions,
  messages,
  threads,
  strategies,
  prompts,
  jobs,
  stripe_checkouts,
  stripe_events,
  purchases,
  production_orders,
  production_requests,
  cancellation_requests,
  strategy_help_reports,
  contact_inquiries,
  outbound_messages,
  otp_challenges,
  refresh_tokens,
  research_artifacts,
  users
RESTART IDENTITY CASCADE;
`;

async function main() {
  await pool.query(WIPE);
  await pool.query(
    `INSERT INTO users (
       email, name, locale, email_verified_at,
       plan_status, trial_started_at, trial_ends_at, prompt_count
     ) VALUES (
       $1, $2, 'pt-BR', now(),
       'trialing', now(), now() + interval '3650 days', 0
     )`,
    [GUEST_EMAIL, 'SpotStrat Guest'],
  );
  const counts = await pool.query(`
    SELECT
      (SELECT count(*)::int FROM users) AS users,
      (SELECT count(*)::int FROM strategies) AS strategies,
      (SELECT count(*)::int FROM alarms) AS alarms,
      (SELECT count(*)::int FROM prompts) AS prompts
  `);
  console.log(JSON.stringify({ ok: true, ...counts.rows[0] }, null, 2));
  await pool.end();
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});