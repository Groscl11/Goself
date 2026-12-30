import { supabase } from '../../lib/supabase';

// HR portal calls. Every function checks on the server that the signed-in user is HR for an active employer.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;
const fail = (e: { message?: string } | null): never => {
  const m = e?.message || 'Something went wrong';
  throw new Error(m === 'Not allowed' ? 'Your account is not linked to a company on BenefitX yet. Ask the BenefitX team to link it.' : m);
};

export const SITE = 'https://benefitx.netlify.app';

export interface HrMe { employer_id: string; slug: string; name: string; domains: string[]; logo_url: string | null; email: string; colleagues: string[] }
/** Counts of 1 or 2 come back as null ("fewer than 3"), so no single employee's activity can be worked out. */
type K = number | null;
export interface HrReport {
  since: string; months_back: number; hidden_below: number;
  staff_verified: K; new_verified: K; staff_who_claimed: K; offers_unlocked: K; marked_used: K; offers_available: number;
  by_month: { month: string; verified: K; unlocked: K }[];
  top_brands: { name: string; unlocked: number }[];
  top_categories: { category: string; unlocked: number }[];
}
export interface Notice { id: string; title: string; body: string; link_url: string | null; starts_on: string; ends_on: string; is_live: boolean; updated_at: string; created_by: string | null }
export interface NoticeInput { id: string | null; title: string; body: string; link_url: string; starts_on: string; ends_on: string; is_live: boolean }
export interface HrRequest { ref: string; topic: string; message: string; status: 'open' | 'in_progress' | 'resolved' | 'spam'; resolution: string | null; created_at: string; by: string }

async function call<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await db.rpc(fn, args);
  if (error) fail(error);
  return data as T;
}

export const fetchMe = () => call<HrMe>('benefitx_hr_me');
export const fetchReport = (months: number) => call<HrReport>('benefitx_hr_report', { p_months: months });
export const fetchNotices = () => call<Notice[]>('benefitx_hr_notices');
export const saveNotice = (n: NoticeInput) => call('benefitx_hr_notice_save', {
  p_id: n.id, p_title: n.title, p_body: n.body, p_link_url: n.link_url, p_starts_on: n.starts_on, p_ends_on: n.ends_on, p_live: n.is_live,
});
export const deleteNotice = (id: string) => call('benefitx_hr_notice_delete', { p_id: id });
export const sendRequest = (topic: string, message: string) => call<{ ref: string }>('benefitx_hr_request', { p_topic: topic, p_message: message });
export const fetchRequests = () => call<HrRequest[]>('benefitx_hr_requests');

export const todayIST = () => new Date(Date.now() + 5.5 * 3600e3).toISOString().slice(0, 10);
export const addDays = (d: string, n: number) => new Date(new Date(d + 'T00:00:00Z').getTime() + n * 864e5).toISOString().slice(0, 10);
export const fmtDate = (d: string) => new Date(d.length === 10 ? d + 'T00:00:00+05:30' : d).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'Asia/Kolkata' });
export const fmtMonth = (m: string) => new Date(m + '-01T00:00:00+05:30').toLocaleDateString('en-IN', { month: 'short', year: 'numeric', timeZone: 'Asia/Kolkata' });
