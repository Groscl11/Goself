// BenefitX cards and card offers (migrations 20261222000030–33).
// Every call goes through an admin database function that checks is_admin() and writes the audit log;
// the tables themselves have no grants. No card numbers are ever entered or stored.
import { supabase } from '../../../lib/supabase';
import type { Category, DiscountKind, PaymentType } from './benefitxApi';

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

async function call<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw new Error(friendly(error.message || 'Something went wrong'));
  return data as T;
}

function friendly(m: string): string {
  if (m.includes('benefitx_cards_slug_key')) return 'Another card already uses that page address.';
  if (m.includes('benefitx_cards_check')) return 'A card name cannot contain a long run of digits. Never enter card numbers.';
  if (m.includes('benefitx_offer_sources_check')) return 'To allow automated reading, add the terms page and the date you read it.';
  return m;
}

export type Network = 'visa' | 'mastercard' | 'rupay' | 'amex' | 'diners' | 'discover' | 'other';
export const NETWORK_LABEL: Record<Network, string> = {
  visa: 'Visa', mastercard: 'Mastercard', rupay: 'RuPay', amex: 'American Express', diners: 'Diners Club', discover: 'Discover', other: 'Other',
};
export type CardKind = 'credit' | 'debit' | 'prepaid';
export const KIND_LABEL: Record<CardKind, string> = { credit: 'Credit', debit: 'Debit', prepaid: 'Prepaid' };

export type SourceKind = 'bank_page' | 'network_page' | 'brand_page' | 'brand_submitted' | 'partner_feed' | 'csv_import' | 'admin';
export const SOURCE_LABEL: Record<SourceKind, string> = {
  bank_page: 'Bank page', network_page: 'Network page', brand_page: 'Brand page', brand_submitted: 'Sent by brand',
  partner_feed: 'Partner feed', csv_import: 'CSV import', admin: 'Entered by team',
};
export type Reading = 'allowed' | 'not_allowed' | 'unreviewed';
export type AgentOutcome = 'confirmed' | 'needs_review' | 'taken_down' | 'expired' | 'not_allowed' | 'unreadable' | 'partial' | 'reviewed';
export const AGENT_LABEL: Record<AgentOutcome, [string, 'green' | 'amber' | 'red' | 'gray' | 'blue']> = {
  confirmed: ['Agent: still listed', 'green'], needs_review: ['Agent: check changes', 'amber'], taken_down: ['Agent: taken down', 'red'],
  expired: ['Agent: ended, taken down', 'red'], not_allowed: ['Agent may not read', 'gray'], unreadable: ['Agent: could not read', 'amber'],
  partial: ['Agent: retrying', 'gray'], reviewed: ['Checked by team', 'blue'],
};

export interface CardRow {
  id: string; slug: string; issuer: string; network: Network; kind: CardKind; card_name: string; variant: string | null;
  official_url: string | null; is_live: boolean; updated_at: string; offers: number; live_offers: number;
}
export type CardInput = Omit<CardRow, 'id' | 'updated_at' | 'offers' | 'live_offers'>;

export interface CardOfferRow {
  id: string; bank: string; payment_type: PaymentType; card_name: string | null; network: Network | null; source_kind: SourceKind;
  brand_name: string; category: Category; title: string; discount_kind: DiscountKind; discount_value: number;
  max_discount: number | null; min_spend: number | null; valid_from: string | null; valid_until: string | null;
  how_to: string | null; terms: string | null; source_url: string; status: 'draft' | 'live' | 'paused';
  verified_on: string | null; verified_by: string | null; updated_at: string; card_ids: string[]; source_reading: Reading;
  agent: { outcome: AgentOutcome | null; note: string | null; proposal: Record<string, unknown> | null; checked_at: string | null } | null;
}
export type CardOfferInput = Omit<CardOfferRow, 'id' | 'status' | 'verified_on' | 'verified_by' | 'updated_at' | 'card_ids' | 'source_reading' | 'agent'>;

export interface SourceRow {
  host: string; name: string | null; terms_url: string | null; automated_reading: Reading; note: string | null;
  reviewed_on: string | null; reviewed_by: string | null; updated_at: string;
}
export interface AgentCheck { ran_at: string; outcome: string; note: string | null; changes: { from: Record<string, unknown>; to: Record<string, unknown> } | null; model: string | null }

export const fetchCards = () => call<CardRow[]>('benefitx_admin_cards');
export const saveCard = (id: string | null, c: CardInput) => call<string>('benefitx_admin_card_save', { p_card: { ...c, id } });
export const setCardLive = (id: string, is_live: boolean) => call<string>('benefitx_admin_card_save', { p_card: { id, is_live } });
export const deleteCard = (id: string) => call<void>('benefitx_admin_card_delete', { p_id: id });

export const fetchCardOffers = () => call<CardOfferRow[]>('benefitx_admin_card_offers');
export const saveCardOffer = (id: string | null, o: CardOfferInput, cardIds: string[]) =>
  call<string>('benefitx_admin_card_offer_save', { p_offer: { ...o, id }, p_card_ids: cardIds });
export const setCardOfferStatus = (id: string, status: 'draft' | 'live' | 'paused') => call<void>('benefitx_admin_card_offer_status', { p_id: id, p_status: status });
export const markCardOfferChecked = (id: string) => call<void>('benefitx_admin_card_offer_checked', { p_id: id });
export const deleteCardOffer = (id: string) => call<void>('benefitx_admin_card_offer_delete', { p_id: id });
export const fetchCardOfferHistory = (id: string) => call<AgentCheck[]>('benefitx_admin_card_offer_history', { p_id: id });
export const importCardOffers = (rows: Record<string, string>[]) =>
  call<{ rows: number; created: number; errors: { row: number; error: string }[] }>('benefitx_admin_card_offers_import', { p_rows: rows });

export const fetchSources = () => call<{ sources: SourceRow[]; unreviewed: string[] }>('benefitx_admin_offer_sources');
export const saveSource = (s: Pick<SourceRow, 'host' | 'name' | 'terms_url' | 'automated_reading' | 'note' | 'reviewed_on'>) => call<void>('benefitx_admin_offer_source_save', { p_source: s });
export const deleteSource = (host: string) => call<void>('benefitx_admin_offer_source_delete', { p_host: host });

export const CSV_COLUMNS = ['bank', 'payment_type', 'cards', 'network', 'brand_name', 'category', 'title', 'discount_kind', 'discount_value',
  'max_discount', 'min_spend', 'valid_from', 'valid_until', 'how_to', 'terms', 'source_url', 'source_kind'] as const;

/** A small CSV reader (quoted fields, commas and new lines inside quotes). Keeps only the known columns. */
export function parseCsv(text: string): { rows: Record<string, string>[]; unknown: string[] } {
  const out: string[][] = [];
  let row: string[] = [], cell = '', quoted = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i++; }
      else if (ch === '"') quoted = false;
      else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') { row.push(cell); cell = ''; }
    else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      row.push(cell); cell = '';
      if (row.some((c) => c.trim() !== '')) out.push(row);
      row = [];
    } else cell += ch;
  }
  row.push(cell);
  if (row.some((c) => c.trim() !== '')) out.push(row);
  const [head = [], ...body] = out;
  const keys = head.map((h) => h.trim().toLowerCase().replace(/^\ufeff/, ''));
  const known = new Set<string>(CSV_COLUMNS);
  return {
    unknown: keys.filter((k) => k && !known.has(k)),
    rows: body.map((r) => Object.fromEntries(keys.map((k, i) => [k, (r[i] ?? '').trim()]).filter(([k, v]) => known.has(k) && v !== ''))),
  };
}
