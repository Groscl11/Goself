import { supabase } from '../../../lib/supabase';

// The benefitx_* tables are newer than the generated database types.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

export type ListingStatus = 'submitted' | 'approved' | 'live' | 'paused' | 'rejected';
export type Audience = 'all_verified' | 'selected_employers' | 'public' | 'students';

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
  brand_id: string | null;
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
  /** Latest result from the checking agent, if it has looked at this listing. */
  agent: AgentState | null;
}

export type AgentOutcome = 'passed' | 'flagged' | 'unreachable' | 'partial';

export interface AgentState {
  listing_id: string;
  outcome: AgentOutcome | null;
  note: string | null;
  checked_at: string | null;
}

export interface AgentCheck {
  id: number;
  ran_at: string;
  outcome: AgentOutcome;
  note: string | null;
  action: 'stamped' | 'paused' | null;
}

export const AGENT_OUTCOME_LABEL: Record<AgentOutcome, string> = {
  passed: 'Agent: passed',
  flagged: 'Agent: problem found',
  unreachable: 'Agent: page not reachable',
  partial: 'Agent: could not finish',
};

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
  'id,title,offer_type,coupon_type,status,valid_until,offer_category,marketplace_status,owner_client_id,brand_id';

function fail(error: { message?: string } | null): never {
  throw new Error(error?.message || 'Something went wrong');
}

async function clientNames(): Promise<Map<string, string>> {
  // Stores and brands both own offers; their ids never overlap, so one lookup serves both.
  const [stores, brands] = await Promise.all([db.from('clients').select('id,name'), db.from('brands').select('id,name')]);
  if (stores.error) fail(stores.error);
  const rows: { id: string; name: string }[] = [...(stores.data || []), ...(brands.data || [])];
  return new Map(rows.map((c) => [c.id, c.name]));
}

function withOwner(rows: Omit<OfferLite, 'ownerName'>[], names: Map<string, string>): OfferLite[] {
  return rows.map((r) => ({ ...r, ownerName: (r.owner_client_id && names.get(r.owner_client_id)) || (r.brand_id && names.get(r.brand_id)) || null }));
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
  const rows = (data || []) as Omit<Listing, 'offer' | 'agent'>[];
  if (rows.length === 0) return [];
  const [offersRes, names, agentRes] = await Promise.all([
    db.from('rewards').select(OFFER_COLUMNS).in('id', rows.map((r) => r.offer_id)),
    clientNames(),
    db.from('benefitx_agent_state').select('listing_id,outcome,note,checked_at'),
  ]);
  if (offersRes.error) fail(offersRes.error);
  const offers = new Map(withOwner(offersRes.data || [], names).map((o) => [o.id, o]));
  // The agent's results are extra detail: if they cannot be read, the list still loads.
  const agent = new Map(((agentRes.data || []) as AgentState[]).filter((a) => a.checked_at).map((a) => [a.listing_id, a]));
  return rows.map((r) => ({ ...r, offer: offers.get(r.offer_id) || null, agent: agent.get(r.id) || null }));
}

/** The checking agent's recent checks of one listing, newest first. */
export async function fetchAgentChecks(listingId: string): Promise<AgentCheck[]> {
  const { data, error } = await db
    .from('benefitx_agent_checks')
    .select('id,ran_at,outcome,note,action')
    .eq('listing_id', listingId)
    .order('ran_at', { ascending: false })
    .limit(20);
  if (error) fail(error);
  return (data || []) as AgentCheck[];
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

export interface SearchRow {
  norm: string;
  sample: string;
  searches: number;
  visitors: number;
  avg_results: number;
  zero: number;
  from_ai: number;
  led_to_unlock: number;
}

export interface SearchReport {
  totals: { searches: number; visitors: number; zero_results: number; from_site: number; from_ai: number; from_api: number; led_to_unlock: number };
  top: SearchRow[];
  gaps: SearchRow[];
}

export async function fetchSearchReport(days: number): Promise<SearchReport> {
  const { data, error } = await db.rpc('benefitx_admin_search_report', { p_days: days });
  if (error) fail(error);
  return data as SearchReport;
}

export interface MilestoneRow { id: string; needed: number; title: string; reward: string; bonus: number; is_active: boolean; earned: number; given: number }
export interface ReferrerRow { member_id: string; email: string; employer: string | null; total: number; in_period: number; same_domain: number; domains: number; points: number; last_at: string }
export interface AwardRow { id: string; email: string; title: string; reward: string; needed: number; earned_at: string; fulfilled_at: string | null; note: string | null }
export interface ReferralReport {
  points_per_invite: number;
  totals: { clicks: number; referrals: number; referrers: number; verified: number; awards_open: number; all_time: number };
  milestones: MilestoneRow[];
  top: ReferrerRow[];
  awards: AwardRow[];
}

export async function fetchReferralReport(days: number): Promise<ReferralReport> {
  const { data, error } = await db.rpc('benefitx_admin_referral_report', { p_days: days });
  if (error) fail(error);
  return data as ReferralReport;
}

export async function saveMilestone(m: { id: string | null; needed: number; title: string; reward: string; bonus: number; is_active: boolean }): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_milestone_save', {
    p_id: m.id, p_needed: m.needed, p_title: m.title, p_reward: m.reward, p_active: m.is_active, p_bonus: m.bonus,
  });
  if (error) fail(error);
}

export async function setAwardGiven(id: string, given: boolean, note?: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_award_set', { p_award: id, p_given: given, p_note: note ?? null });
  if (error) fail(error);
}

export interface StoreItem {
  id: string; title: string; description: string | null; cost: number; unlock: number; kind: 'code' | 'manual';
  offer_id: string | null; offer_title: string | null; stock: number | null; per_member: number; is_active: boolean;
  left: number | null; redeemed: number; to_send: number;
}
export interface RedemptionRow { id: string; email: string; title: string; kind: 'code' | 'manual'; cost: number; status: 'issued' | 'pending' | 'sent' | 'cancelled'; note: string | null; created_at: string }
export interface ContestRow {
  id: string; title: string; prize: string; winners: number; starts_at: string; ends_at: string; is_active: boolean;
  state: 'upcoming' | 'live' | 'ended'; entrants: number; leaders: { rank: number; email: string; invites: number; domains: number }[];
}
export interface RewardsReport {
  points_per_invite: number;
  points: { earned: number; spent: number; outstanding: number; holders: number };
  items: StoreItem[];
  redemptions: RedemptionRow[];
  contests: ContestRow[];
}
export type StoreItemInput = Pick<StoreItem, 'title' | 'description' | 'cost' | 'unlock' | 'kind' | 'offer_id' | 'stock' | 'per_member' | 'is_active'> & { id: string | null };
export type ContestInput = Pick<ContestRow, 'title' | 'prize' | 'winners' | 'starts_at' | 'ends_at' | 'is_active'> & { id: string | null };

export async function fetchRewardsReport(): Promise<RewardsReport> {
  const { data, error } = await db.rpc('benefitx_admin_rewards_report');
  if (error) fail(error);
  return data as RewardsReport;
}

/** RewardHub offers a store reward can give codes from. */
export async function fetchOfferChoices(): Promise<{ id: string; title: string; coupon_type: string | null; status: string | null }[]> {
  const { data, error } = await db.from('rewards').select('id,title,coupon_type,status').order('created_at', { ascending: false }).limit(500);
  if (error) fail(error);
  return data || [];
}

export async function savePointsPerInvite(points: number): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_points_setting', { p_points: points });
  if (error) fail(error);
}

export async function saveStoreItem(i: StoreItemInput): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_store_item_save', {
    p_id: i.id, p_title: i.title, p_description: i.description, p_cost: i.cost, p_unlock: i.unlock, p_kind: i.kind,
    p_offer: i.offer_id, p_stock: i.stock, p_per_member: i.per_member, p_active: i.is_active,
  });
  if (error) fail(error);
}

export async function setRedemption(id: string, status: 'sent' | 'pending' | 'cancelled', note?: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_redemption_set', { p_id: id, p_status: status, p_note: note ?? null });
  if (error) fail(error);
}

export async function saveContest(c: ContestInput): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_contest_save', {
    p_id: c.id, p_title: c.title, p_prize: c.prize, p_winners: c.winners, p_starts: c.starts_at, p_ends: c.ends_at, p_active: c.is_active,
  });
  if (error) fail(error);
}

export async function adjustPoints(email: string, delta: number, note: string): Promise<number> {
  const { data, error } = await db.rpc('benefitx_admin_points_adjust', { p_email: email, p_delta: delta, p_note: note });
  if (error) fail(error);
  return Number(data);
}

export type TicketKind = 'support' | 'partnership' | 'creator' | 'employer' | 'placement';
export type TicketStatus = 'open' | 'in_progress' | 'resolved' | 'spam';
export interface TicketRow {
  id: string; ref: string; kind: TicketKind; name: string; email: string; company: string | null; topic: string | null;
  excerpt: string; status: TicketStatus; verified: boolean; created_at: string; updated_at: string; notes: number;
}
export interface TicketInbox {
  counts: { open: number; in_progress: number; resolved: number; spam: number; support: number; partnership: number; creator: number; oldest_open: string | null };
  rows: TicketRow[];
}
export interface TicketNote { id: string; kind: 'note' | 'status'; body: string; author: string | null; created_at: string }
export interface TicketDetail {
  id: string; ref: string; kind: TicketKind; name: string; email: string; phone: string | null; company: string | null; topic: string | null;
  message: string; details: Record<string, string>; status: TicketStatus; resolution: string | null; resolved_at: string | null;
  created_at: string; updated_at: string; verified: boolean; verified_employer: string | null; others: number; notes: TicketNote[];
}

export async function fetchTickets(status: string | null, kind: TicketKind | null, search: string): Promise<TicketInbox> {
  const { data, error } = await db.rpc('benefitx_admin_tickets', { p_status: status, p_kind: kind, p_search: search || null });
  if (error) fail(error);
  return data as TicketInbox;
}

export async function fetchTicket(id: string): Promise<TicketDetail> {
  const { data, error } = await db.rpc('benefitx_admin_ticket', { p_id: id });
  if (error) fail(error);
  return data as TicketDetail;
}

export async function setTicketStatus(id: string, status: TicketStatus, resolution?: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_ticket_set', { p_id: id, p_status: status, p_resolution: resolution ?? null });
  if (error) fail(error);
}

export async function addTicketNote(id: string, body: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_ticket_note', { p_id: id, p_body: body });
  if (error) fail(error);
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

/** Switch on the offer behind a listing (a brand's new offer waits for this). */
export async function switchOfferOn(listingId: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_offer_switch_on', { p_listing: listingId });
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

export type FeedbackReason = 'rejected' | 'expired' | 'terms' | 'minimum' | 'other';
export const FEEDBACK_REASON_LABEL: Record<FeedbackReason, string> = {
  rejected: 'Code not accepted', expired: 'Brand said it had ended', terms: "Didn't apply to the purchase", minimum: 'Minimum spend higher than shown', other: 'Something else',
};
export interface ListingFeedback { worked: number; failed: number; worked_30d: number; failed_30d: number; failed_7d: number; saved_total: number; saves: number }
export interface FeedbackRow { listing_id: string; email: string; worked: boolean; reason: FeedbackReason | null; note: string | null; saved_amount: number | null; at: string }
export interface FeedbackReport {
  by_listing: Record<string, ListingFeedback>;
  saves: Record<string, number>;
  totals: { answers: number; worked: number; saved_total: number; claims: number };
  latest: FeedbackRow[];
}
/** What people who claimed offers said, and how many saved each one. Extra detail: the Listings screen still loads without it. */
export async function fetchFeedbackReport(): Promise<FeedbackReport | null> {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const { data, error } = await (supabase as any).rpc('benefitx_admin_feedback_report');
  return error ? null : (data as FeedbackReport);
}

// ── Sales and bank/card offers ──────────────────────────────────────────────

export interface SaleRow {
  id: string; slug: string; name: string; summary: string | null; details: string | null;
  starts_on: string; ends_on: string; is_live: boolean; listing_ids: string[];
}
export type SaleInput = Pick<SaleRow, 'slug' | 'name' | 'summary' | 'details' | 'starts_on' | 'ends_on'>;
export type PaymentType = 'credit_card' | 'debit_card' | 'credit_emi' | 'debit_emi' | 'upi' | 'wallet' | 'netbanking';
export const PAYMENT_LABEL: Record<PaymentType, string> = {
  credit_card: 'Credit card', debit_card: 'Debit card', credit_emi: 'Credit card EMI', debit_emi: 'Debit card EMI', upi: 'UPI', wallet: 'Wallet', netbanking: 'Net banking',
};
export type DiscountKind = 'percent' | 'flat' | 'cashback_percent' | 'cashback_flat';
export const DISCOUNT_LABEL: Record<DiscountKind, string> = {
  percent: '% instant discount', flat: '₹ instant discount', cashback_percent: '% cashback', cashback_flat: '₹ cashback',
};
export interface BankOfferRow {
  id: string; bank: string; payment_type: PaymentType; card_name: string | null; brand_name: string; category: Category; title: string;
  discount_kind: DiscountKind; discount_value: number; max_discount: number | null; min_spend: number | null;
  valid_from: string | null; valid_until: string | null; how_to: string | null; terms: string | null; source_url: string;
  sale_id: string | null; status: 'draft' | 'live' | 'paused'; verified_on: string | null; verified_by: string | null;
}
export type BankOfferInput = Omit<BankOfferRow, 'id' | 'status' | 'verified_by'>;

export async function fetchSales(): Promise<SaleRow[]> {
  const [s, l] = await Promise.all([
    db.from('benefitx_sales').select('id,slug,name,summary,details,starts_on,ends_on,is_live').order('starts_on', { ascending: false }),
    db.from('benefitx_sale_listings').select('sale_id,listing_id'),
  ]);
  if (s.error) fail(s.error);
  if (l.error) fail(l.error);
  const by = new Map<string, string[]>();
  for (const r of (l.data || []) as { sale_id: string; listing_id: string }[]) by.set(r.sale_id, [...(by.get(r.sale_id) || []), r.listing_id]);
  return ((s.data || []) as Omit<SaleRow, 'listing_ids'>[]).map((r) => ({ ...r, listing_ids: by.get(r.id) || [] }));
}
export async function saveSale(id: string | null, fields: SaleInput): Promise<void> {
  const { error } = id ? await db.from('benefitx_sales').update(fields).eq('id', id) : await db.from('benefitx_sales').insert(fields);
  if (error) fail(error);
}
export async function setSaleLive(id: string, is_live: boolean): Promise<void> {
  const { error } = await db.from('benefitx_sales').update({ is_live }).eq('id', id);
  if (error) fail(error);
}
export async function deleteSale(id: string): Promise<void> {
  const { error } = await db.from('benefitx_sales').delete().eq('id', id);
  if (error) fail(error);
}
/** Make a sale's offers exactly this list. */
export async function setSaleListings(saleId: string, before: string[], after: string[]): Promise<void> {
  const add = after.filter((x) => !before.includes(x)), drop = before.filter((x) => !after.includes(x));
  if (add.length) {
    const { error } = await db.from('benefitx_sale_listings').insert(add.map((listing_id) => ({ sale_id: saleId, listing_id })));
    if (error) fail(error);
  }
  if (drop.length) {
    const { error } = await db.from('benefitx_sale_listings').delete().eq('sale_id', saleId).in('listing_id', drop);
    if (error) fail(error);
  }
}

export async function fetchBankOffers(): Promise<BankOfferRow[]> {
  const { data, error } = await db.from('benefitx_bank_offers').select('*').order('bank').order('brand_name').order('created_at', { ascending: false });
  if (error) fail(error);
  return data || [];
}
export async function saveBankOffer(id: string | null, fields: BankOfferInput): Promise<void> {
  const { error } = id ? await db.from('benefitx_bank_offers').update(fields).eq('id', id) : await db.from('benefitx_bank_offers').insert(fields);
  if (error) fail(error);
}
export async function setBankOffer(id: string, patch: Partial<Pick<BankOfferRow, 'status' | 'verified_on'>>): Promise<void> {
  const { error } = await db.from('benefitx_bank_offers').update(patch).eq('id', id);
  if (error) fail(error);
}
export async function deleteBankOffer(id: string): Promise<void> {
  const { error } = await db.from('benefitx_bank_offers').delete().eq('id', id);
  if (error) fail(error);
}

export interface PublicReport { reveals: Record<string, number>; bank_clicks: Record<string, number> }
/** Code reveals on offers open to everyone, and clicks on bank offers. Extra detail: screens load without it. */
export async function fetchPublicReport(days = 30): Promise<PublicReport | null> {
  const { data, error } = await db.rpc('benefitx_admin_public_report', { p_days: days });
  return error ? null : (data as PublicReport);
}

// ── Featured (paid) placement ────────────────────────────────────────────────

export interface Placement { id: string; listing_id: string; starts_on: string; ends_on: string; amount_inr: number | null; note: string | null; created_at: string }
/** Featured slots. Shown first on the site and always labelled "Sponsored". */
export async function fetchPlacements(): Promise<Placement[]> {
  const { data, error } = await db.rpc('benefitx_admin_placements');
  if (error) fail(error);
  return (data as Placement[]) || [];
}
export async function savePlacement(v: { id: string | null; listing_id: string; starts_on: string; ends_on: string; amount_inr: number | null; note: string }): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_placement_save', {
    p_id: v.id, p_listing: v.listing_id, p_starts: v.starts_on, p_ends: v.ends_on, p_amount: v.amount_inr, p_note: v.note,
  });
  if (error) fail(error);
}
export async function deletePlacement(id: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_placement_delete', { p_id: id });
  if (error) fail(error);
}

// ── Follows and email alerts ────────────────────────────────────────────────

export interface AlertReport {
  members_following: number;
  follows: number;
  top: { kind: 'brand' | 'category'; target: string; n: number }[];
  switched_off: { new_offers: number; company_offers: number; expiring: number; digest: number };
  emails: Partial<Record<'new_offers' | 'expiring' | 'digest', { sent: number; failed: number; queued: number }>>;
  days: number;
}
/** Who follows what, and the alert emails sent. Extra detail: the screen loads without it. */
export async function fetchAlertReport(days = 30): Promise<AlertReport | null> {
  const { data, error } = await db.rpc('benefitx_admin_alert_report', { p_days: days });
  return error ? null : (data as AlertReport);
}

// ---- Brand profiles: logo, tagline, about and website shown on the site's brand pages ----
export interface BrandProfile { logo_url: string | null; website_url: string | null; tagline: string | null; about: string | null; is_active: boolean; updated_at: string }
export interface BrandRow {
  slug: string; name: string; offers: number; gift_cards: number; store: number; bank: number; on_site: boolean;
  profile: BrandProfile | null;
  /** What the RewardHub brand record of the same name already has; used on the site when no profile is set. */
  fallback: { logo_url: string | null; website_url: string | null; about: string | null } | null;
}
export interface BrandProfileInput { slug: string; name: string; logo_url: string; website_url: string; tagline: string; about: string; is_active: boolean }

export async function fetchBrandProfiles(): Promise<BrandRow[]> {
  const { data, error } = await db.rpc('benefitx_admin_brand_profiles');
  if (error) fail(error);
  return (data || []) as BrandRow[];
}

export async function saveBrandProfile(p: BrandProfileInput): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_brand_profile_save', {
    p_slug: p.slug, p_name: p.name, p_logo_url: p.logo_url, p_website_url: p.website_url,
    p_tagline: p.tagline, p_about: p.about, p_active: p.is_active,
  });
  if (error) fail(error);
}

const LOGO_TYPES: Record<string, string> = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp' };
/** Uploads a logo to public storage and returns its address. PNG, JPG or WebP up to 512 KB (no SVG: it can carry scripts). */
export async function uploadBrandLogo(slug: string, file: File): Promise<string> {
  const ext = LOGO_TYPES[file.type];
  if (!ext) throw new Error('Use a PNG, JPG or WebP image.');
  if (file.size > 512 * 1024) throw new Error('Logo must be 512 KB or smaller.');
  const path = `benefitx/brand-logos/${slug}-${Date.now().toString(36)}.${ext}`;
  const { error } = await supabase.storage.from('media').upload(path, file, { contentType: file.type, upsert: false, cacheControl: '31536000' });
  if (error) fail(error);
  return supabase.storage.from('media').getPublicUrl(path).data.publicUrl;
}

// ---- Employer / HR portal: which Goself users are HR for which employer ----
export interface HrLink { user_id: string; employer_id: string; email: string; full_name: string | null; role: string; added_at: string }
export async function fetchHrLinks(): Promise<HrLink[]> {
  const { data, error } = await db.rpc('benefitx_admin_employer_hr', { p_employer_id: null });
  if (error) fail(error);
  return (data || []) as HrLink[];
}
/** Goself users with the Employer (HR) role, for linking. */
export async function fetchHrUsers(): Promise<{ id: string; email: string; full_name: string | null }[]> {
  const { data, error } = await db.from('profiles').select('id,email,full_name').eq('role', 'employer').order('email');
  if (error) fail(error);
  return data || [];
}
export async function linkHr(userId: string, employerId: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_employer_hr_link', { p_user_id: userId, p_employer_id: employerId });
  if (error) fail(error);
}
export async function unlinkHr(userId: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_employer_hr_unlink', { p_user_id: userId });
  if (error) fail(error);
}

// ── Students: college email domains ─────────────────────────────────────────

export interface StudentDomain { domain: string; institution: string; created_at: string; students: number }
export interface StudentOverview { domains: StudentDomain[]; students_verified: number; student_offers_live: number }
/** College domains the team added (beyond .ac.in, .edu.in and .edu, which count automatically). */
export async function fetchStudentDomains(): Promise<StudentOverview> {
  const { data, error } = await db.rpc('benefitx_admin_student_domains');
  if (error) fail(error);
  return data as StudentOverview;
}
export async function saveStudentDomain(domain: string, institution: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_student_domain_save', { p_domain: domain, p_institution: institution });
  if (error) fail(error);
}
export async function removeStudentDomain(domain: string): Promise<void> {
  const { error } = await db.rpc('benefitx_admin_student_domain_remove', { p_domain: domain });
  if (error) fail(error);
}
