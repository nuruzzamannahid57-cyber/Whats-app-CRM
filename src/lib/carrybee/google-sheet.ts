/**
 * Server-only Google Sheets roster export (the admin "Sync from Google
 * Sheet" action). Reads the single-tab view-only roster sheet with a
 * service-account JWT (RS256) — no OAuth flow, no user tokens, and the
 * credentials never leave the server.
 *
 * Requires GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON (the service account key
 * JSON as a string) and GOOGLE_SHEET_ID (the spreadsheet id). The sheet
 * must be shared with the service account's email as Viewer.
 */

import { createSign } from 'node:crypto';

export interface GoogleSheetEnv {
  GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON?: string;
  GOOGLE_SHEET_ID?: string;
}

interface ServiceAccountKey {
  client_email?: string;
  private_key?: string;
}

const SHEET_RANGE = 'Sheet1';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';
const SCOPE = 'https://www.googleapis.com/auth/spreadsheets.readonly';

export type SheetEnv = GoogleSheetEnv | NodeJS.ProcessEnv;

export function sheetSyncConfigured(env: SheetEnv): boolean {
  return Boolean(
    env.GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON?.trim() &&
      env.GOOGLE_SHEET_ID?.trim()
  );
}

function base64UrlEncode(value: Buffer | string): string {
  return Buffer.from(value)
    .toString('base64')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/, '');
}

async function serviceAccountAccessToken(
  env: SheetEnv,
  fetchImpl: typeof fetch
): Promise<string> {
  const raw = env.GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON?.trim();
  const sheetId = env.GOOGLE_SHEET_ID?.trim();
  if (!raw || !sheetId) {
    throw new Error(
      'Google Sheet sync is not configured (GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON and GOOGLE_SHEET_ID are required).'
    );
  }

  let key: ServiceAccountKey;
  try {
    key = JSON.parse(raw) as ServiceAccountKey;
  } catch {
    throw new Error('GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON is not valid JSON.');
  }
  if (!key.client_email || !key.private_key) {
    throw new Error(
      'GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON must contain client_email and private_key.'
    );
  }

  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claims = base64UrlEncode(
    JSON.stringify({
      iss: key.client_email,
      scope: SCOPE,
      aud: TOKEN_URL,
      iat: now,
      exp: now + 3600,
    })
  );
  const signatureInput = `${header}.${claims}`;
  const signer = createSign('RSA-SHA256');
  signer.update(signatureInput);
  const signature = base64UrlEncode(signer.sign(key.private_key));
  const assertion = `${signatureInput}.${signature}`;

  const response = await fetchImpl(TOKEN_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  });
  if (!response.ok) {
    throw new Error(
      `Google token exchange failed (${response.status}). Check the service account key.`
    );
  }
  const payload = (await response.json()) as { access_token?: string };
  if (!payload.access_token) {
    throw new Error('Google token exchange returned no access token.');
  }
  return payload.access_token;
}

function csvEscape(value: string): string {
  return /[",\n\r]/.test(value) ? `"${value.replace(/"/g, '""')}"` : value;
}

/**
 * Fetch the roster sheet and return it as CSV text (the same shape the
 * upload box accepts), so upload and sheet sync share one parser.
 */
export async function fetchSheetRosterCsv(
  env: SheetEnv,
  fetchImpl: typeof fetch = fetch
): Promise<string> {
  const sheetId = env.GOOGLE_SHEET_ID?.trim();
  const accessToken = await serviceAccountAccessToken(env, fetchImpl);
  const url = new URL(
    `https://sheets.googleapis.com/v4/spreadsheets/${encodeURIComponent(
      sheetId ?? ''
    )}/values/${encodeURIComponent(SHEET_RANGE)}`
  );
  const response = await fetchImpl(url, {
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  if (!response.ok) {
    if (response.status === 404) {
      throw new Error(
        'Google Sheet not found — check GOOGLE_SHEET_ID and that the sheet tab is named "Sheet1".'
      );
    }
    if (response.status === 403) {
      throw new Error(
        'Google Sheet access denied — share the sheet with the service account email as Viewer.'
      );
    }
    throw new Error(`Google Sheet fetch failed (${response.status}).`);
  }
  const payload = (await response.json()) as {
    values?: Array<Array<string | null>>;
  };
  const rows = payload.values ?? [];
  return rows
    .map((row) => row.map((cell) => csvEscape(cell ?? '')).join(','))
    .join('\n');
}
