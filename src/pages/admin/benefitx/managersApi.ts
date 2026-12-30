import { supabase } from '../../../lib/supabase';
import type { Scope } from './managerAccess';

// BenefitX managers and the offers screen they use. Every call is a benefitx_admin_manager* (admins only) or
// benefitx_mgr_* (admins, and managers with the "offers" permission) function in RewardHub.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

async function call<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw new Error(error.message || 'Something went wrong.');
  return data as T;
}

export interface Manager {
  user_id: string; email: string; full_name: string | null; sections: Scope[]; last_sign_in_at: string | null; created_at: string;
}
export const fetchManagers = () => call<Manager[]>('benefitx_admin_managers');
export const saveManager = (email: string, sections: Scope[]) =>
  call<void>('benefitx_admin_manager_save', { p_email: email.trim(), p_sections: sections });
export const removeManager = (userId: string) => call<void>('benefitx_admin_manager_remove', { p_user_id: userId });

export type RewardType = 'flat_discount' | 'percentage_discount' | 'upto_discount' | 'fixed_value' | 'free_item' | 'other';
export type OfferAudience = 'public' | 'all_verified' | 'students';
export type OfferCategory = 'shopping' | 'travel' | 'food' | 'electronics' | 'health' | 'finance' | 'other';
export type OfferStatus = 'submitted' | 'approved' | 'live' | 'paused' | 'rejected';

export const REWARD_TYPES: { id: RewardType; label: string; value?: string }[] = [
  { id: 'percentage_discount', label: '% off', value: 'Percent (1 to 100)' },
  { id: 'flat_discount', label: '₹ off', value: 'Rupees off' },
  { id: 'upto_discount', label: 'Up to ₹ off', value: 'Up to (₹)' },
  { id: 'fixed_value', label: 'Fixed value', value: 'Worth (₹)' },
  { id: 'free_item', label: 'Free item' },
  { id: 'other', label: 'Other' },
];
export const AUDIENCES: { id: OfferAudience; label: string; hint: string }[] = [
  { id: 'public', label: 'Everyone', hint: 'Shown on Deals; anyone can see the code.' },
  { id: 'all_verified', label: 'Employees', hint: 'Employee Offers; the code shows after work email sign-in.' },
  { id: 'students', label: 'Students', hint: 'Shown to people signed in with a college email.' },
];
export const CATEGORIES: OfferCategory[] = ['shopping', 'travel', 'food', 'electronics', 'health', 'finance', 'other'];

export interface Offer {
  id: string; brand_id: string | null; brand: string | null; title: string; code: string | null; link: string | null;
  reward_type: RewardType | 'manual'; value: number | null; max: number | null; min: number | null;
  description: string | null; terms: string | null; steps: string | null; valid_until: string | null;
  coupon_type: 'generic' | 'unique' | null; category: OfferCategory; audience: OfferAudience; status: OfferStatus;
  verified_on: string | null; verified_by: string | null; went_live_at: string | null; updated_at: string;
}
export interface OfferInput {
  id: string | null; brand_id: string | null; new_brand: string; new_brand_site: string; title: string; code: string; link: string;
  reward_type: RewardType; value: string; max: string; min: string; description: string; terms: string; steps: string;
  valid_until: string; category: OfferCategory; audience: OfferAudience;
}

const num = (v: string) => (v.trim() === '' ? null : Number(v));
/** "2027-01-31" (a date input) to the end of that day in India. */
const endOfDayIST = (d: string) => (d ? `${d}T23:59:59+05:30` : null);

export const fetchOffers = () => call<Offer[]>('benefitx_mgr_offers');
export const fetchBrandChoices = () => call<{ id: string; name: string; website_url: string | null }[]>('benefitx_mgr_brand_choices');
export const saveOffer = (o: OfferInput) => call<string>('benefitx_mgr_offer_save', {
  p_id: o.id, p_brand_id: o.brand_id, p_new_brand: o.new_brand, p_new_brand_site: o.new_brand_site, p_title: o.title,
  p_code: o.code, p_link: o.link, p_reward_type: o.reward_type, p_value: num(o.value), p_max: num(o.max), p_min: num(o.min),
  p_description: o.description, p_terms: o.terms, p_steps: o.steps, p_valid_until: endOfDayIST(o.valid_until),
  p_category: o.category, p_audience: o.audience,
});
export const setOffer = (id: string, action: 'checked' | 'live' | 'pause') => call<void>('benefitx_mgr_offer_set', { p_id: id, p_action: action });
