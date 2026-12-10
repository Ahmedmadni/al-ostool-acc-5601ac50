import type { PostgrestError } from "@supabase/supabase-js";
import { supabase } from "@/integrations/supabase/client";

type B4ReadRpcName = "onexa_b4_close_precheck" | "onexa_b4_trial_balance";
type B4ReadRpcResult = { data: unknown; error: PostgrestError | null };
type B4ReadRpc = (
  name: B4ReadRpcName,
  args: Record<string, string>,
) => Promise<B4ReadRpcResult>;

// These review-only RPCs are not installed in the connected database yet, so
// generated Database types cannot include them. Response validators remain the
// runtime boundary; this narrow adapter only avoids weakening the whole client.
const callReadRpc = supabase.rpc.bind(supabase) as unknown as B4ReadRpc;

export function callB4ReadRpc(
  name: B4ReadRpcName,
  args: Record<string, string>,
): Promise<B4ReadRpcResult> {
  return callReadRpc(name, args);
}
