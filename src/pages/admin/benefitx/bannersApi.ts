import { supabase } from '../../../lib/supabase';

// BenefitX marketing banners: every read and write goes through benefitx_admin_banner_* functions, which check
// is_admin() in RewardHub. The banner tables have no grants. Images go to the public "benefitx-banners" bucket,
// where only admins may upload, replace or remove files.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

async function call<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw new Error(error.message || 'Something went wrong.');
  return data as T;
}

export type Placement = 'home_hero' | 'home_strip' | 'brands_top' | 'deals_top' | 'employee_top';
export type Audience = 'all' | 'verified' | 'employer';
export type BannerState = 'live' | 'scheduled' | 'paused' | 'ended';

export const PLACEMENTS: { id: Placement; label: string; where: string; size: string; onSite: boolean; path: string }[] = [
  { id: 'home_hero', label: 'Home: main banner', where: 'Home page, under the headline. Rotates.', size: '2304 × 720 px (16:5)', onSite: true, path: '/' },
  { id: 'home_strip', label: 'Home: slim strip', where: 'Home page, between brands and employers.', size: '640 × 400 px', onSite: true, path: '/' },
  { id: 'brands_top', label: 'Brands page: top', where: 'Brands page (/brands), under the heading. Rotates.', size: '2304 × 600 px (≈4:1)', onSite: true, path: '/brands' },
  { id: 'deals_top', label: 'Deals page: top', where: 'Deals page (/offers), under the heading. Rotates.', size: '2304 × 600 px (≈4:1)', onSite: true, path: '/offers' },
  { id: 'employee_top', label: 'Employee Offers: top', where: 'Employee Offers page (/corporate), under the hero. Rotates.', size: '2304 × 600 px (≈4:1)', onSite: true, path: '/corporate' },
];
export const AUDIENCE_LABEL: Record<Audience, string> = { all: 'Everyone', verified: 'Verified employees', employer: 'One employer' };

export interface Banner {
  id: string; placement: Placement; title: string; subtitle: string | null; image_url: string | null; alt_text: string | null;
  link_url: string | null; cta_label: string | null; starts_at: string | null; ends_at: string | null; priority: number;
  is_active: boolean; audience: Audience; employer_slug: string | null; impressions: number; clicks: number;
  impressions_7d: number; clicks_7d: number; ctr: number | null; state: BannerState; created_at: string; updated_at: string;
}
export interface BannerInput {
  id: string | null; placement: Placement; title: string; subtitle: string; image_url: string; alt_text: string;
  link_url: string; cta_label: string; starts_at: string; ends_at: string; is_active: boolean; audience: Audience; employer_slug: string;
}

/** "2026-12-24T10:30" from the browser (local time) to ISO, or null. */
const toIso = (v: string) => (v ? new Date(v).toISOString() : null);
/** ISO to the value a datetime-local input expects, in the browser's time. */
export const toLocalInput = (iso: string | null) => {
  if (!iso) return '';
  const d = new Date(iso);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
};

export const fetchBanners = () => call<Banner[]>('benefitx_admin_banners');
export const saveBanner = (v: BannerInput, priority: number | null = null) => call<string>('benefitx_admin_banner_save', {
  p_id: v.id, p_placement: v.placement, p_title: v.title.trim(), p_subtitle: v.subtitle, p_image_url: v.image_url, p_alt_text: v.alt_text,
  p_link_url: v.link_url.trim(), p_cta_label: v.cta_label, p_starts_at: toIso(v.starts_at), p_ends_at: toIso(v.ends_at),
  p_priority: priority, p_active: v.is_active, p_audience: v.audience, p_employer_slug: v.audience === 'employer' ? v.employer_slug : null,
});
export const setBannerActive = (id: string, active: boolean) => call<void>('benefitx_admin_banner_set_active', { p_id: id, p_active: active });
export const reorderBanners = (placement: Placement, ids: string[]) => call<void>('benefitx_admin_banner_reorder', { p_placement: placement, p_ids: ids });

const BUCKET = 'benefitx-banners';
const TYPES: Record<string, string> = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp' };
const MAX_BYTES = 2 * 1024 * 1024;

/** Uploads a banner image and returns its public address. PNG, JPG or WebP up to 2 MB (no SVG: it can carry scripts). */
export async function uploadBannerImage(placement: Placement, file: File): Promise<string> {
  const ext = TYPES[file.type];
  if (!ext) throw new Error('Use a PNG, JPG or WebP image.');
  if (file.size > MAX_BYTES) throw new Error('The image must be 2 MB or smaller. Export it as WebP or JPG at about 80% quality.');
  const path = `${placement}/${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
  const { error } = await supabase.storage.from(BUCKET).upload(path, file, { contentType: file.type, upsert: false, cacheControl: '31536000' });
  if (error) throw new Error(error.message || 'Upload failed.');
  return supabase.storage.from(BUCKET).getPublicUrl(path).data.publicUrl;
}

/** The path inside our bucket for a stored image, or null for anything else (images in "media" or on the site are left alone). */
const storedPath = (url: string | null) => {
  const m = url && /\/storage\/v1\/object\/public\/benefitx-banners\/([A-Za-z0-9._/-]+)$/.exec(url);
  return m ? m[1] : null;
};

/** Deletes a banner, then its stored image. If the image cannot be removed the banner is still gone; the file is only orphaned. */
export async function deleteBanner(id: string): Promise<void> {
  const img = await call<string | null>('benefitx_admin_banner_delete', { p_id: id });
  const path = storedPath(img);
  if (path) await supabase.storage.from(BUCKET).remove([path]);
}

/** Removes an uploaded image that was replaced in the editor before saving. Best effort. */
export async function discardUpload(url: string): Promise<void> {
  const path = storedPath(url);
  if (path) await supabase.storage.from(BUCKET).remove([path]);
}

export const LINK_OK = /^(\/([A-Za-z0-9._~?=&%#-][A-Za-z0-9._~/?=&%#-]*)?|https:\/\/[a-z0-9.-]+\.[a-z]{2,}(\/[^\s"'<>]*)?)$/;
