import { supabase } from '../../../lib/supabase';

// Gift card price history (migration 20261222000040). The table has no grants: admins read and
// change it only through these is_admin()-checked functions.
// The functions are newer than the generated database types.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

export type HistorySource = 'agent' | 'team' | 'system' | 'backfill' | 'sample';
export interface GcHistoryRow {
  id: number; platform_id: string; platform: string; rate_id: string | null; day: string;
  discount_pct: number; fee_pct: number; net_pct: number; condition: string | null;
  checked_on: string; checked_at: string; source: HistorySource; excluded: boolean;
}
export interface GcHistoryBrand { id: string; slug: string; name: string; is_active: boolean }

export const SOURCE_LABEL: Record<HistorySource, string> = {
  agent: 'Agent', team: 'Team', system: 'System', backfill: 'Backfilled', sample: 'Sample (made up)',
};

function check(error: { message?: string } | null) {
  if (error) throw new Error(error.message || 'Something went wrong. Try again.');
}

/** One brand's recorded rates, newest first, including rows left out of the public history. */
export async function fetchGcHistory(brandId: string, days: number): Promise<GcHistoryRow[]> {
  const { data, error } = await db.rpc('benefitx_admin_gc_history', { p_brand: brandId, p_days: days });
  check(error);
  return ((data as GcHistoryRow[]) || []).map((r) => ({ ...r, discount_pct: Number(r.discount_pct), fee_pct: Number(r.fee_pct), net_pct: Number(r.net_pct) }));
}

/** Leave a wrong row out of the public history, or put it back. Audit-logged by the database. */
export async function setGcHistoryExcluded(id: number, excluded: boolean): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_gc_history_exclude', { p_id: id, p_excluded: excluded });
  check(error);
}

export async function fetchGcHistoryBrands(): Promise<GcHistoryBrand[]> {
  const { data, error } = await db.from('benefitx_gc_brands').select('id, slug, name, is_active').order('name');
  check(error);
  return (data as GcHistoryBrand[]) || [];
}

/** What a ₹1,000 card cost after the discount and any fee. */
export const priceOf1000 = (net: number) => Math.round(1000 * (1 - net / 100));
