import { supabase } from '../../../lib/supabase';

// The benefitx_* tables are newer than the generated database types.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

export type ListingStatus = 'submitted' | 'approved' | 'live' | 'paused' | 'rejected';
export type Audience = 'all_verified' | 'selected_employers' | 'public';

export const CATEGORIES = ['shopping', 'travel', 'food', 'electronics', 'health', 'finance', 'other'] as const;
export type Category = (typeof CATEGORIES)[number];

/** A listing may go live only if it was checked within this many days (enforced in the database). */
export const CHECK_WINDOW_DAYS = 30;

export interface Employer {
  id: string;
  slug: string;
  name: string;
  domains: string[];
  color: string | null;
  is_active: boolean;
  created_at: string;
}

export interface OfferLite {
  id: string;
  title: string;
  offer_type: string | null;
  coupon_type: 'unique' | 'generic' | null;
  status: string | null;
  valid_until: string | null;
  offer_category: string | null;
  marketplace_status: string | null;
  owner_client_id: string | null;
  ownerName: string | null;
}

export interface Listing {
  id: string;
  offer_id: string;
  status: ListingStatus;
  source: 'admin' | 'store' | 'brand';
  audience: Audience;
  employer_ids: string[];
  category: Category;
  public_comparison: string | null;
  verified_on: string | null;
  verified_by: string | null;
  review_note: string | null;
  went_live_at: string | null;
  created_at: string;
  updated_at: string;
  offer: OfferLite | null;
}

export interface CodeStats {
  offer_id: string;
  total: number;
  available: number;
  assigned: number;
  redeemed: number;
}

export interface MemberRow {
  id: string;
  email_masked: string;
  domain: string;
  employer_id: string | null;
  employer_name: string | null;
  verified_at: string | null;
  created_at: string;
  claims: number;
}

export interface Overview {
  days: number;
  listings: Partial<Record<ListingStatus, number>>;
  stale_live: number;
  employers: number;
  members_total: number;
  members_verified: number;
  members_new: number;
  claims: number;
  redeemed: number;
  views: number;
  visitors: number;
  unlock_clicks: number;
  sources: { source: string; views: number }[];
  crawlers: { bot: string; hits: number }[];
  top_pages: { path: string; views: number; visitors: number }[];
  per_day: { day: string; views: number }[];
}

// Never select generic_coupon_code or redemption links here: codes do not
// belong on an admin list screen.
const OFFER_COLUMNS =
  'id,title,offer_type,coupon_type,status,valid_until,offer_category,marketplace_status,owner_client_id';

function fail(error: { message?: string } | null): never {
  throw new Error(error?.message || 'Something went wrong');
}

async function clientNames(): Promise<Map<string, string>> {
  const { data, error } = await db.from('clients').select('id,name');
  if (error) fail(error);
  return new Map((data || []).map((c: { id: string; name: string }) => [c.id, c.name]));
}

function withOwner(rows: Omit<OfferLite, 'ownerName'>[], names: Map<string, string>): OfferLite[] {
  return rows.map((r) => ({ ...r, ownerName: (r.owner_client_id && names.get(r.owner_client_id)) || null }));
}

export async function fetchEmployers(): Promise<Employer[]> {
  const { data, error } = await db.from('benefitx_employers').select('*').order('name');
  if (error) fail(error);
  return data || [];
}

export async function fetchListings(): Promise<Listing[]> {
  const { data, error } = await db
    .from('benefitx_listings')
    .select('*')
    .order('created_at', { ascending: false })
    .order('id');
  if (error) fail(error);
  const rows = (data || []) as Omit<Listing, 'offer'>[];
  if (rows.length === 0) return [];
  const [offersRes, names] = await Promise.all([
    db.from('rewards').select(OFFER_COLUMNS).in('id', rows.map((r) => r.offer_id)),
    clientNames(),
  ]);
  if (offersRes.error) fail(offersRes.error);
  const offers = new Map(withOwner(offersRes.data || [], names).map((o) => [o.id, o]));
  return rows.map((r) => ({ ...r, offer: offers.get(r.offer_id) || null }));
}

/** RewardHub offers that are not on BenefitX yet. */
export async function fetchUnlistedOffers(): Promise<OfferLite[]> {
  const [offersRes, listedRes, names] = await Promise.all([
    db.from('rewards').select(OFFER_COLUMNS).order('created_at', { ascending: false }).limit(500),
    db.from('benefitx_listings').select('offer_id'),
    clientNames(),
  ]);
  if (offersRes.error) fail(offersRes.error);
  if (listedRes.error) fail(listedRes.error);
  const listed = new Set((listedRes.data || []).map((l: { offer_id: string }) => l.offer_id));
  return withOwner(offersRes.data || [], names).filter((o) => !listed.has(o.id));
}

export async function fetchCodeStats(): Promise<Map<string, CodeStats>> {
  const { data, error } = await db.rpc('benefitx_admin_code_stats');
  if (error) fail(error);
  return new Map(
    (data || []).map((r: CodeStats) => [
      r.offer_id,
      {
        offer_id: r.offer_id,
        total: Number(r.total),
        available: Number(r.available),
        assigned: Number(r.assigned),
        redeemed: Number(r.redeemed),
      },
    ]),
  );
}

export async function fetchMembers(): Promise<MemberRow[]> {
  const { data, error } = await db.rpc('benefitx_admin_members', { p_limit: 1000 });
  if (error) fail(error);
  return (data || []).map((m: MemberRow) => ({ ...m, claims: Number(m.claims) }));
}

export async function fetchOverview(days: number): Promise<Overview> {
  const { data, error } = await db.rpc('benefitx_admin_overview', { p_days: days });
  if (error) fail(error);
  return data as Overview;
}

export async function addListings(
  offerIds: string[],
  fields: { audience: Audience; employer_ids: string[]; category: Category },
): Promise<void> {
  const { error } = await db
    .from('benefitx_listings')
    .insert(offerIds.map((offer_id) => ({ offer_id, status: 'approved', source: 'admin', ...fields })));
  if (error) fail(error);
}

export async function updateListing(
  id: string,
  patch: Partial<Pick<Listing, 'status' | 'audience' | 'employer_ids' | 'category' | 'public_comparison' | 'verified_on' | 'review_note'>>,
): Promise<void> {
  const { error } = await db.from('benefitx_listings').update(patch).eq('id', id);
  if (error) fail(error);
}

export async function removeListing(id: string): Promise<void> {
  const { error } = await db.from('benefitx_listings').delete().eq('id', id);
  if (error) fail(error);
}

export async function saveEmployer(
  id: string | null,
  fields: { name: string; slug: string; domains: string[]; color: string | null },
): Promise<void> {
  const q = id
    ? db.from('benefitx_employers').update(fields).eq('id', id)
    : db.from('benefitx_employers').insert(fields);
  const { error } = await q;
  if (error) fail(error);
}

export async function setEmployerActive(id: string, is_active: boolean): Promise<void> {
  const { error } = await db.from('benefitx_employers').update({ is_active }).eq('id', id);
  if (error) fail(error);
}

export async function deleteEmployer(id: string): Promise<void> {
  const { error } = await db.from('benefitx_employers').delete().eq('id', id);
  if (error) fail(error);
}

// ── Small helpers shared by the screens ─────────────────────────────────────

/** Today's date in India, as YYYY-MM-DD. */
export function todayIST(): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata' }).format(new Date());
}

export function daysSince(date: string | null): number | null {
  if (!date) return null;
  const then = new Date(`${date}T00:00:00+05:30`).getTime();
  const now = new Date(`${todayIST()}T00:00:00+05:30`).getTime();
  return Math.round((now - then) / 86_400_000);
}

export function isCheckFresh(date: string | null): boolean {
  const d = daysSince(date);
  return d !== null && d <= CHECK_WINDOW_DAYS;
}

export function formatDate(value: string | null): string {
  if (!value) return '—';
  return new Date(value.length === 10 ? `${value}T00:00:00+05:30` : value).toLocaleDateString('en-IN', {
    day: 'numeric',
    month: 'short',
    year: 'numeric',
    timeZone: 'Asia/Kolkata',
  });
}

export function slugify(text: string): string {
  return text
    .toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 60);
}

export const STATUS_LABEL: Record<ListingStatus, string> = {
  submitted: 'Awaiting review',
  approved: 'Ready',
  live: 'Live',
  paused: 'Paused',
  rejected: 'Rejected',
};

export const CATEGORY_LABEL: Record<Category, string> = {
  shopping: 'Shopping',
  travel: 'Travel',
  food: 'Food',
  electronics: 'Electronics',
  health: 'Health',
  finance: 'Finance',
  other: 'Other',
};
