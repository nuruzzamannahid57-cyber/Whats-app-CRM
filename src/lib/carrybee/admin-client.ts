import { createClient, type SupabaseClient } from '@supabase/supabase-js';

// Lazy, shared service-role client for roster sync work. Server-only:
// the service-role key must never reach a browser bundle.
let _adminClient: SupabaseClient | null = null;

export function carrybeeAdmin(): SupabaseClient {
  if (!_adminClient) {
    _adminClient = createClient(
      process.env.NEXT_PUBLIC_SUPABASE_URL!,
      process.env.SUPABASE_SERVICE_ROLE_KEY!,
      { auth: { persistSession: false } }
    );
  }
  return _adminClient;
}
