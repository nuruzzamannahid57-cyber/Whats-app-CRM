// ============================================================
// GET /api/account/members
//
// Lists the members the caller is allowed to see in Settings →
// Team members:
//   - CarryBee super admin: every member of the account
//   - CarryBee team lead:   only the members under the teams they
//                           lead (scoped server-side; the client
//                           never receives anyone else)
//   - anyone else:          403
//
// Field visibility
//   Sensitive fields (email) are returned only when the caller is
//   admin+. Agents and viewers see name + avatar + role + joined
//   date only. This mirrors the design decision from the planning
//   phase: "agent/viewer sees names only".
// ============================================================

import { NextResponse } from 'next/server';

import { requireCarryBeeTeamMembersView, toErrorResponse } from '@/lib/auth/account';
import { canManageMembers, isAccountRole } from '@/lib/auth/roles';
import type { AccountMember } from '@/types';
import { getT } from '@/lib/i18n/translate';

const t = getT('Api');

interface ProfileRow {
  user_id: string;
  full_name: string | null;
  email: string | null;
  avatar_url: string | null;
  account_role: string;
  epid: string | null;
  created_at: string;
}

export async function GET() {
  try {
    // Super admins see the whole account; team leads are scoped to the
    // members under the teams they lead; anyone else gets 403.
    const { ctx, leadTeamIds } = await requireCarryBeeTeamMembersView();

    // Team-lead scope: the profiles of every user who shares a team
    // the caller leads (RLS on team_members only reveals those rows).
    let scopedUserIds: string[] | null = null;
    if (leadTeamIds) {
      if (leadTeamIds.length === 0) {
        scopedUserIds = [];
      } else {
        const { data: teamRows, error: teamError } = await ctx.supabase
          .from('team_members')
          .select('user_id')
          .in('team_id', leadTeamIds);
        if (teamError) {
          console.error(
            '[GET /api/account/members] team scope fetch error:',
            teamError
          );
          return NextResponse.json(
            { error: t('account.members.loadFailed') },
            { status: 500 }
          );
        }
        scopedUserIds = [
          ...new Set((teamRows ?? []).map((row) => row.user_id)),
        ];
      }
      if (scopedUserIds.length === 0) {
        return NextResponse.json({ members: [] });
      }
    }

    // RLS on profiles allows reading any row whose account matches
    // the caller's, so this query is naturally account-scoped.
    let query = ctx.supabase
      .from('profiles')
      .select(
        'user_id, full_name, email, avatar_url, account_role, epid, created_at'
      )
      .eq('account_id', ctx.accountId);
    if (scopedUserIds) {
      query = query.in('user_id', scopedUserIds);
    }
    const { data, error } = await query.order('created_at', {
      ascending: true,
    });

    if (error) {
      console.error('[GET /api/account/members] fetch error:', error);
      return NextResponse.json(
        { error: t('account.members.loadFailed') },
        { status: 500 }
      );
    }

    const canSeeEmails = canManageMembers(ctx.role);

    const members: AccountMember[] = (data as ProfileRow[]).flatMap((row) => {
      // Defensive: the DB enum should never let an unknown role
      // through, but if a migration ever broadens the enum without
      // updating TS, skip the row rather than crash the page.
      if (!isAccountRole(row.account_role)) return [];
      return [
        {
          user_id: row.user_id,
          full_name: row.full_name ?? '',
          email: canSeeEmails ? row.email : null,
          avatar_url: row.avatar_url,
          role: row.account_role,
          epid: canSeeEmails ? row.epid : null,
          joined_at: row.created_at,
        },
      ];
    });

    return NextResponse.json({ members });
  } catch (err) {
    return toErrorResponse(err);
  }
}
