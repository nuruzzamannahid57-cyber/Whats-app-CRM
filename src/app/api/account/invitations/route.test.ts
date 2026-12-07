import { beforeEach, describe, expect, it, vi } from 'vitest';
import { NextResponse } from 'next/server';

const mocks = vi.hoisted(() => ({
  requireSuperAdmin: vi.fn(),
  insert: vi.fn(),
}));

vi.mock('@/lib/auth/account', () => ({
  requireCarryBeeSuperAdmin: mocks.requireSuperAdmin,
  toErrorResponse: () => NextResponse.json({ error: 'unexpected' }, { status: 500 }),
}));

vi.mock('@/lib/rate-limit', () => ({
  checkRateLimit: () => ({ success: true }),
  rateLimitResponse: () => NextResponse.json({ error: 'rate limited' }, { status: 429 }),
  RATE_LIMITS: { adminAction: {} },
}));

const { POST } = await import('./route');

function makeRequest(headers: Record<string, string>) {
  return new Request('https://internal.invalid/api/account/invitations', {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...headers },
    body: JSON.stringify({ role: 'agent' }),
  });
}

function successInsert() {
  mocks.insert.mockReturnValue({
    select: () => ({
      single: async () => ({
        data: {
          id: 'invite-1',
          role: 'agent',
          label: null,
          expires_at: '2030-01-01T00:00:00.000Z',
          created_at: '2029-01-01T00:00:00.000Z',
        },
        error: null,
      }),
    }),
  });
}

beforeEach(() => {
  delete process.env.NEXT_PUBLIC_SITE_URL;
  delete process.env.ALLOWED_INVITE_HOSTS;
  mocks.requireSuperAdmin.mockResolvedValue({
    userId: 'super-admin-1',
    accountId: 'account-1',
    supabase: { from: () => ({ insert: mocks.insert }) },
  });
  successInsert();
});

describe('POST /api/account/invitations — trusted origin resolution', () => {
  it('fails closed rather than creating an invite for an untrusted Host', async () => {
    const response = await POST(makeRequest({ host: 'wacrm.tech' }));
    const payload = await response.json();

    expect(response.status).toBe(503);
    expect(JSON.stringify(payload)).not.toContain('wacrm.tech');
    expect(mocks.insert).not.toHaveBeenCalled();
  });

  it('fails closed when both Host and X-Forwarded-Host are spoofed', async () => {
    process.env.ALLOWED_INVITE_HOSTS = 'crm.carrybee.com';
    const response = await POST(
      makeRequest({ host: 'wacrm.tech', 'x-forwarded-host': 'wacrm.tech' })
    );
    const payload = await response.json();

    expect(response.status).toBe(503);
    expect(JSON.stringify(payload)).not.toContain('wacrm.tech');
    expect(mocks.insert).not.toHaveBeenCalled();
  });

  it('ignores an untrusted X-Forwarded-Host and uses the allow-listed Host', async () => {
    process.env.ALLOWED_INVITE_HOSTS = 'crm.carrybee.com';
    const response = await POST(
      makeRequest({ host: 'crm.carrybee.com', 'x-forwarded-host': 'wacrm.tech' })
    );
    const payload = await response.json();

    expect(response.status).toBe(201);
    expect(payload.url).toMatch(/^https:\/\/crm\.carrybee\.com\/join\//);
    expect(payload.url).not.toContain('wacrm.tech');
    expect(mocks.insert).toHaveBeenCalledOnce();
  });
});
