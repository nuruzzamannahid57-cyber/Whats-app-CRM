import { beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  requireSuperAdmin: vi.fn(),
}));

// Keep the real toErrorResponse so a ForbiddenError surfaces as 403 —
// this is the "unreachable for non-super-admins" assertion.
vi.mock('@/lib/auth/account', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/auth/account')>();
  return {
    ...actual,
    requireCarryBeeSuperAdmin: mocks.requireSuperAdmin,
  };
});

const { GET, POST } = await import('./route');
const { ForbiddenError } = await import('@/lib/auth/account');

beforeEach(() => {
  mocks.requireSuperAdmin.mockReset();
  delete process.env.GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON;
  delete process.env.GOOGLE_SHEET_ID;
});

describe('GET /api/carrybee/roster', () => {
  it('is unreachable for non-super-admins (403, no env leak)', async () => {
    mocks.requireSuperAdmin.mockRejectedValue(
      new ForbiddenError('Super admin access required.')
    );
    process.env.GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON = '{"client_email":"x@y.iam.gserviceaccount.com"}';
    process.env.GOOGLE_SHEET_ID = 'secret-sheet-id';

    const response = await GET();
    const text = JSON.stringify(await response.json());

    expect(response.status).toBe(403);
    expect(text).not.toContain('secret-sheet-id');
    expect(text).not.toContain('serviceaccount');
  });

  it('reports sheet sync availability to a super admin', async () => {
    mocks.requireSuperAdmin.mockResolvedValue({ userId: 'sa-1' });
    let response = await GET();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ sheetSyncAvailable: false });

    process.env.GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON =
      '{"client_email":"x@y.iam.gserviceaccount.com","private_key":"k"}';
    process.env.GOOGLE_SHEET_ID = 'sheet-1';
    response = await GET();
    expect(await response.json()).toEqual({ sheetSyncAvailable: true });
  });
});

describe('POST /api/carrybee/roster', () => {
  it('is unreachable for non-super-admins (403 before any parsing)', async () => {
    mocks.requireSuperAdmin.mockRejectedValue(
      new ForbiddenError('Super admin access required.')
    );

    const response = await POST(
      new Request('https://internal.invalid/api/carrybee/roster', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ csv: 'not-even,a,roster' }),
      })
    );

    expect(response.status).toBe(403);
    const payload = await response.json();
    expect(payload.error).toMatch(/super admin/i);
  });

  it('rejects a body that is neither csv nor sync', async () => {
    mocks.requireSuperAdmin.mockResolvedValue({ userId: 'sa-1' });

    const response = await POST(
      new Request('https://internal.invalid/api/carrybee/roster', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({}),
      })
    );

    expect(response.status).toBe(400);
    const payload = await response.json();
    expect(payload.error).toMatch(/exactly one of/i);
  });
});
