import { supabase } from '../../../lib/supabase';

// BenefitX affiliate cashback: every read and write goes through benefitx_admin_cb_* functions,
// which check is_admin() in RewardHub. The cashback tables themselves have no grants.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

async function call<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw new Error(error.message || 'Something went wrong.');
  return data as T;
}

export type CbStatus = 'pending' | 'confirmed' | 'paid' | 'rejected';

export interface CbNetwork {
  id: string; slug: string; name: string; adapter: string; postback_on: boolean; is_demo: boolean; is_active: boolean;
  notes: string | null; updated_at: string; programmes: number; pending: number; postbacks_24h: number; last_postback: string | null;
}
export interface CbNetworkInput { id: string | null; slug: string; name: string; adapter: string; postback_on: boolean; is_demo: boolean; is_active: boolean; notes: string }

export interface CbProgramme {
  id: string; network_id: string; network: string; network_demo: boolean; brand_name: string; brand_slug: string; tracking_url: string;
  rate_type: 'percent' | 'flat'; rate_value: number; rate_upto: boolean; valid_from: string; valid_until: string | null; terms: string | null;
  is_active: boolean; live: boolean; clicks_30d: number; txns: number;
}
export interface CbProgrammeInput {
  id: string | null; network_id: string; brand_name: string; tracking_url: string; rate_type: 'percent' | 'flat'; rate_value: string;
  rate_upto: boolean; valid_from: string; valid_until: string; terms: string; is_active: boolean;
}

export interface CbTxn {
  id: string; network: string; network_demo: boolean; network_txn_id: string; click_id: string | null; member_email: string | null;
  brand_name: string | null; order_amount: number | null; commission: number | null; points: number; status: CbStatus;
  status_note: string | null; source: 'postback' | 'manual' | 'csv' | 'demo'; occurred_at: string; confirmed_at: string | null; paid_at: string | null;
}
export interface CbTxnList { counts: Partial<Record<CbStatus, number>>; points: Partial<Record<CbStatus, number>>; items: CbTxn[] }
export interface CbEvent { from: string | null; to: string; points: number | null; actor: string; by: string | null; source: string | null; note: string | null; at: string }
export interface CbImportRow { txn: string; click?: string; email?: string; brand?: string; status: string; amount?: string; commission?: string; points?: string; date?: string; note?: string }
export interface CbImportResult { rows: number; counts: Record<string, number>; problems: { row: number; problem: string }[] }

export const fetchCbNetworks = () => call<{ points_per_rupee: number; networks: CbNetwork[] }>('benefitx_admin_cb_networks');
export const saveCbNetwork = (v: CbNetworkInput) => call<string>('benefitx_admin_cb_network_save', {
  p_id: v.id, p_slug: v.slug.trim(), p_name: v.name.trim(), p_adapter: v.adapter.trim(), p_postback_on: v.postback_on,
  p_is_demo: v.is_demo, p_active: v.is_active, p_notes: v.notes,
});
export const saveCbPointsPerRupee = (n: number) => call<number>('benefitx_admin_cb_settings', { p_points_per_rupee: n });

export const fetchCbProgrammes = () => call<CbProgramme[]>('benefitx_admin_cb_programmes');
export const saveCbProgramme = (v: CbProgrammeInput) => call<string>('benefitx_admin_cb_programme_save', {
  p_id: v.id, p_network: v.network_id, p_brand: v.brand_name.trim(), p_tracking_url: v.tracking_url.trim(), p_rate_type: v.rate_type,
  p_rate_value: Number(v.rate_value), p_upto: v.rate_upto, p_from: v.valid_from || null, p_until: v.valid_until || null,
  p_terms: v.terms, p_active: v.is_active,
});

export const fetchCbTxns = (status: CbStatus | null) => call<CbTxnList>('benefitx_admin_cb_transactions', { p_status: status, p_limit: 500 });
export const fetchCbEvents = (id: string) => call<CbEvent[]>('benefitx_admin_cb_txn_events', { p_id: id });
export const setCbTxn = (id: string, action: 'confirm' | 'reject' | 'pay', note?: string, points?: number | null) =>
  call<string>('benefitx_admin_cb_txn_set', { p_id: id, p_action: action, p_note: note || null, p_points: points ?? null });
export const payAllConfirmed = () => call<number>('benefitx_admin_cb_pay_confirmed');
export const importCbRows = (network: string, rows: CbImportRow[], source: 'csv' | 'manual') =>
  call<CbImportResult>('benefitx_admin_cb_import', { p_network: network, p_rows: rows, p_source: source });

export const OUTCOME_TEXT: Record<string, string> = {
  created: 'added', updated: 'updated', unchanged: 'already up to date', paid_already: 'already paid', not_allowed: 'not allowed',
  invalid: 'could not be read', paid: 'paid as points', not_confirmed: 'not confirmed yet', no_member: 'has no member', not_found: 'not found',
};

export const rateText = (p: Pick<CbProgramme, 'rate_type' | 'rate_value' | 'rate_upto'>) =>
  `${p.rate_upto ? 'Up to ' : ''}${p.rate_type === 'percent' ? `${Number(p.rate_value)}%` : `₹${Number(p.rate_value).toLocaleString('en-IN')}`}`;

/** Env var the BenefitX site reads for a network's postback secret. The value is set in Netlify, never here. */
export const secretEnvName = (slug: string) => `CASHBACK_SECRET_${slug.toUpperCase().replace(/-/g, '_')}`;
export const SITE = 'https://benefitx.netlify.app';

/**
 * Minimal CSV reader: commas, quoted fields with "" escapes, first row is the header.
 * Headers (any order, case ignored): txn, click, email, brand, status, amount, commission, points, date, note.
 */
export function parseCsv(text: string): { rows: CbImportRow[]; error: string | null } {
  const lines: string[][] = [];
  let field = '', row: string[] = [], q = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) {
      if (c === '"' && text[i + 1] === '"') { field += '"'; i++; } else if (c === '"') q = false; else field += c;
    } else if (c === '"') q = true;
    else if (c === ',') { row.push(field); field = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(field); field = ''; if (row.some((x) => x.trim())) lines.push(row); row = []; }
    else field += c;
  }
  row.push(field); if (row.some((x) => x.trim())) lines.push(row);
  if (lines.length < 2) return { rows: [], error: 'The file needs a header row and at least one row.' };
  const head = lines[0].map((h) => h.trim().toLowerCase());
  const known = ['txn', 'click', 'email', 'brand', 'status', 'amount', 'commission', 'points', 'date', 'note'];
  if (!head.includes('txn') || !head.includes('status')) return { rows: [], error: 'The header must include txn and status.' };
  const unknown = head.filter((h) => h && !known.includes(h));
  if (unknown.length) return { rows: [], error: `Unknown columns: ${unknown.join(', ')}.` };
  if (lines.length - 1 > 2000) return { rows: [], error: 'At most 2,000 rows at a time.' };
  const rows = lines.slice(1).map((l) => {
    const o: Record<string, string> = {};
    head.forEach((h, i) => { if (h) o[h] = (l[i] ?? '').trim(); });
    return o as unknown as CbImportRow;
  });
  return { rows, error: null };
}
