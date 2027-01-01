/**
 * Supabase client factory for Dhira worker registry and auth coordination.
 * @module @dhira/dsh-shared/supabase
 */

import { createClient, type SupabaseClient as SupabaseClientType } from '@supabase/supabase-js'

/** Create a Supabase client with service role key (server-side only, never exposed to browser). */
export function createSupabaseAdminClient(
  supabaseUrl: string,
  supabaseServiceRoleKey: string,
): SupabaseClientType {
  return createClient(supabaseUrl, supabaseServiceRoleKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
    global: {
      // Bound every Supabase HTTP request so a stalled network cannot hang startup.
      fetch: (input, init) => fetch(input, {
        ...init,
        signal: AbortSignal.timeout(5000),
      }),
    },
  })
}

/** Create a Supabase client with anon key (for frontend / limited access). */
export function createSupabaseAnonClient(
  supabaseUrl: string,
  supabaseAnonKey: string,
): SupabaseClientType {
  return createClient(supabaseUrl, supabaseAnonKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  })
}

/** Validate that required Supabase env vars are present. */
export function validateSupabaseEnv(
  supabaseUrl: string | undefined,
  supabaseAnonKey: string | undefined,
  supabaseServiceRoleKey: string | undefined,
): { url: string; anonKey: string; serviceRoleKey: string } {
  const missing: string[] = []
  if (!supabaseUrl) missing.push('SUPABASE_URL')
  if (!supabaseAnonKey) missing.push('SUPABASE_ANON_KEY')
  if (!supabaseServiceRoleKey) missing.push('SUPABASE_SERVICE_ROLE_KEY')
  if (missing.length > 0) {
    throw new Error(
      `dhira-shared: missing required Supabase environment variables: ${missing.join(', ')}`,
    )
  }
  return { url: supabaseUrl!, anonKey: supabaseAnonKey!, serviceRoleKey: supabaseServiceRoleKey! }
}
