// ============================================================
// /api/carrybee/roster/apply — the confirmed write pass.
//
//   POST { csv | sync, inputHash } — applies the roster the admin
//   dry-ran. Re-parses server-side: validation errors abort, and
//   inputHash must match the diff that was confirmed (a sheet that
//   changed in between forces a fresh dry run, HTTP 409).
//
// Writes: teams, carrybee_user_provisions, carrybee_provision_teams,
// existing profiles, memberships (carrybee_sync_memberships), and one
// carrybee_audit_log row (actor, counts, input hash — no PII).
// Never invites, never deactivates, never emails.
// ============================================================

import { NextResponse } from 'next/server';

import { requireCarryBeeSuperAdmin, toErrorResponse } from '@/lib/auth/account';
import {
  applyRoster,
  resolveRosterSource,
  RosterInputChangedError,
  RosterValidationError,
} from '@/lib/carrybee/roster-service';
import { carrybeeAdmin } from '@/lib/carrybee/admin-client';
import { checkRateLimit, rateLimitResponse, RATE_LIMITS } from '@/lib/rate-limit';

export const dynamic = 'force-dynamic';

const MAX_CSV_BYTES = 512 * 1024;

export async function POST(request: Request) {
  try {
    const ctx = await requireCarryBeeSuperAdmin();
    const limit = checkRateLimit(`admin:rosterApply:${ctx.userId}`, RATE_LIMITS.adminAction);
    if (!limit.success) return rateLimitResponse(limit);

    const body = (await request.json().catch(() => null)) as
      | { csv?: unknown; sync?: unknown; inputHash?: unknown; confirm?: unknown }
      | null;
    if (!body || typeof body.inputHash !== 'string' || body.confirm !== true) {
      return NextResponse.json(
        { error: 'A confirmed dry run is required: pass inputHash and confirm: true.' },
        { status: 400 }
      );
    }
    if (typeof body.csv === 'string' && body.csv.length > MAX_CSV_BYTES) {
      return NextResponse.json({ error: 'CSV is too large.' }, { status: 400 });
    }

    const source = await resolveRosterSource(body, process.env);

    // applyRoster re-parses and refuses validation errors itself, then
    // checks the confirmed input hash — a stale diff can never reach
    // the write path.
    const result = await applyRoster(
      carrybeeAdmin(),
      source,
      body.inputHash,
      ctx.userId
    );
    return NextResponse.json(result);
  } catch (error) {
    if (error instanceof RosterInputChangedError) {
      return NextResponse.json({ error: error.message }, { status: 409 });
    }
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
