// ============================================================
// /api/carrybee/roster — the admin Roster screen's analyze pass.
//
//   GET  — whether Google Sheet sync is configured (server-only env).
//   POST — ALWAYS a dry run: parse + full diff, nothing written.
//          Body: { csv } (paste/upload) OR { sync: true } (Google Sheet).
//
// Super admin only (requireCarryBeeSuperAdmin, enforced server-side
// regardless of what the UI hides). Apply lives in ./apply.
// ============================================================

import { NextResponse } from 'next/server';

import { requireCarryBeeSuperAdmin, toErrorResponse } from '@/lib/auth/account';
import { sheetSyncConfigured } from '@/lib/carrybee/google-sheet';
import {
  analyzeRoster,
  resolveRosterSource,
  RosterValidationError,
} from '@/lib/carrybee/roster-service';
import { carrybeeAdmin } from '@/lib/carrybee/admin-client';
import { checkRateLimit, rateLimitResponse, RATE_LIMITS } from '@/lib/rate-limit';

export const dynamic = 'force-dynamic';

const MAX_CSV_BYTES = 512 * 1024;

export async function GET() {
  try {
    await requireCarryBeeSuperAdmin();
    return NextResponse.json({ sheetSyncAvailable: sheetSyncConfigured(process.env) });
  } catch (error) {
    return toErrorResponse(error);
  }
}

export async function POST(request: Request) {
  try {
    const ctx = await requireCarryBeeSuperAdmin();
    const limit = checkRateLimit(`admin:rosterAnalyze:${ctx.userId}`, RATE_LIMITS.adminAction);
    if (!limit.success) return rateLimitResponse(limit);

    const body = (await request.json().catch(() => null)) as
      | { csv?: unknown; sync?: unknown }
      | null;
    if (!body) {
      return NextResponse.json({ error: 'Request body required.' }, { status: 400 });
    }
    if (typeof body.csv === 'string' && body.csv.length > MAX_CSV_BYTES) {
      return NextResponse.json({ error: 'CSV is too large.' }, { status: 400 });
    }

    const source = await resolveRosterSource(body, process.env);
    const result = await analyzeRoster(carrybeeAdmin(), source);
    return NextResponse.json({
      ...result,
      sheetSyncAvailable: sheetSyncConfigured(process.env),
    });
  } catch (error) {
    if (error instanceof RosterValidationError) {
      return NextResponse.json(
        { error: 'The roster has validation errors.', details: error.errors },
        { status: 400 }
      );
    }
    if (error instanceof Error && /Google Sheet|not configured|CSV|exactly one of/i.test(error.message)) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }
    return toErrorResponse(error);
  }
}
