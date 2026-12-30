import { useCallback, useEffect, useMemo, useState } from 'react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { supabase } from '../../../lib/supabase';
import { formatDate } from './benefitxApi';
import { GC_CATEGORIES, GC_CATEGORY_LABEL, type GcCategory } from './gcCategories';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';
import { GcHistoryView } from './BenefitxGcHistory';

// The benefitx_gc_* tables are newer than the generated database types.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

type Delivery = 'instant' | 'hours' | 'same_day' | 'days_1_2' | 'physical';
interface Brand { id: string; slug: string; name: string; category: GcCategory; about: string | null; where_used: string | null; is_active: boolean }
interface Platform { id: string; slug: string; name: string; url: string; note: string | null; is_active: boolean }
interface Rate {
  id: string; brand_id: string; platform_id: string; discount_pct: number; fee_pct: number; condition: string | null;
  min_value: number | null; max_value: number | null; delivery: Delivery; delivery_note: string | null;
  validity_months: number | null; url: string; checked_on: string; is_active: boolean; checked_by_agent?: boolean;
}
type Proposal = Partial<Pick<Rate, 'discount_pct' | 'fee_pct' | 'delivery' | 'min_value' | 'max_value' | 'validity_months' | 'condition'>>;
interface AgentState { rate_id: string; outcome: 'confirmed' | 'updated' | 'needs_review' | 'unreadable' | 'partial' | null; note: string | null; proposal: Proposal | null; checked_at: string | null }
type Clicks = Record<string, { total: number; d30: number }>;

const DELIVERY: Record<Delivery, string> = {
  instant: 'Instant (by email or in the app)',
  hours: 'Within a few hours',
  same_day: 'Same day',
  days_1_2: '1 to 2 days',
  physical: 'Physical card, 3 to 7 days',
};
const DELIVERY_SHORT: Record<Delivery, string> = { instant: 'Instant', hours: 'Few hours', same_day: 'Same day', days_1_2: '1–2 days', physical: 'Physical, 3–7 days' };
const STALE_DAYS = 30;
const n = (v: number | null | undefined) => (v ?? 0).toLocaleString('en-IN');
const today = () => new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' });
const daysOld = (d: string) => Math.floor((Date.now() - new Date(`${d}T00:00:00+05:30`).getTime()) / 86400000);
const slugify = (s: string) => s.toLowerCase().replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 60);
const isHttps = (s: string) => /^https:\/\/\S+$/.test(s.trim());
/** What a ₹1,000 card costs after the discount and any fee. */
const payFor1000 = (r: Pick<Rate, 'discount_pct' | 'fee_pct'>) => Math.round(1000 * (1 - Number(r.discount_pct) / 100 + Number(r.fee_pct) / 100));
const text = (v: string) => v.trim() || null;
const num = (v: string) => (v.trim() === '' ? null : Number(v));

function check(error: { message?: string; code?: string } | null) {
  if (!error) return;
  if (error.code === '23505') throw new Error('That already exists. Each name is used once, and each brand has one rate per platform.');
  throw new Error(error.message || 'Something went wrong');
}

function Stat({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <Card padding="sm">
      <p className="text-xs font-medium text-gray-500">{label}</p>
      <p className="mt-1 text-2xl font-bold text-gray-900">{value}</p>
      {sub && <p className="mt-0.5 text-xs text-gray-500">{sub}</p>}
    </Card>
  );
}

function BrandModal({ brand, onClose, onSave }: { brand: Brand | null; onClose: () => void; onSave: (v: Omit<Brand, 'id' | 'is_active'>) => Promise<void> }) {
  const [name, setName] = useState(brand?.name ?? '');
  const [category, setCategory] = useState<GcCategory>(brand?.category ?? 'shopping');
  const [about, setAbout] = useState(brand?.about ?? '');
  const [whereUsed, setWhereUsed] = useState(brand?.where_used ?? '');
  const [busy, setBusy] = useState(false);
  const slug = brand?.slug ?? slugify(name);
  const valid = name.trim().length >= 2 && slug.length > 0;
  return (
    <Modal title={brand ? `Edit ${brand.name}` : 'Add a gift card brand'} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={!valid || busy} onClick={async () => { setBusy(true); await onSave({ slug, name: name.trim(), category, about: text(about), where_used: text(whereUsed) }); setBusy(false); }}>{busy ? 'Saving…' : 'Save'}</Button>
      </>}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="gc-b-name">Brand name</label>
          <input id="gc-b-name" className={inputClass} maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="The brand whose gift card this is" />
          {slug && <p className="mt-1 text-xs text-gray-500">Page address: /gift-cards/{slug}{brand ? ' (cannot be changed)' : ''}</p>}
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-b-cat">Category</label>
          <select id="gc-b-cat" className={inputClass} value={category} onChange={(e) => setCategory(e.target.value as GcCategory)}>
            {GC_CATEGORIES.map((c) => <option key={c} value={c}>{GC_CATEGORY_LABEL[c]}</option>)}
          </select>
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-b-where">Where the card can be used (optional)</label>
          <input id="gc-b-where" className={inputClass} maxLength={200} value={whereUsed} onChange={(e) => setWhereUsed(e.target.value)} placeholder="e.g. On the brand's website and app. Not in stores." />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-b-about">Things a buyer should know (optional)</label>
          <textarea id="gc-b-about" className={inputClass} rows={3} maxLength={300} value={about} onChange={(e) => setAbout(e.target.value)} placeholder="e.g. Cannot be combined with other gift cards. No refunds once issued." />
        </div>
      </div>
    </Modal>
  );
}

function PlatformModal({ platform, onClose, onSave }: { platform: Platform | null; onClose: () => void; onSave: (v: Omit<Platform, 'id' | 'is_active'>) => Promise<void> }) {
  const [name, setName] = useState(platform?.name ?? '');
  const [url, setUrl] = useState(platform?.url ?? 'https://');
  const [note, setNote] = useState(platform?.note ?? '');
  const [busy, setBusy] = useState(false);
  const slug = platform?.slug ?? slugify(name);
  const valid = name.trim().length >= 2 && slug.length > 0 && isHttps(url);
  return (
    <Modal title={platform ? `Edit ${platform.name}` : 'Add a platform'} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={!valid || busy} onClick={async () => { setBusy(true); await onSave({ slug, name: name.trim(), url: url.trim(), note: text(note) }); setBusy(false); }}>{busy ? 'Saving…' : 'Save'}</Button>
      </>}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="gc-p-name">Platform name</label>
          <input id="gc-p-name" className={inputClass} maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="The site or app that sells gift cards" />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-p-url">Website</label>
          <input id="gc-p-url" className={inputClass} maxLength={300} value={url} onChange={(e) => setUrl(e.target.value)} />
          {!isHttps(url) && url.length > 8 && <p className="mt-1 text-xs text-red-700">Must start with https://</p>}
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-p-note">Note for buyers (optional)</label>
          <input id="gc-p-note" className={inputClass} maxLength={200} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Needs the platform's app and a completed KYC" />
        </div>
      </div>
    </Modal>
  );
}

type RateInput = Omit<Rate, 'id' | 'is_active' | 'checked_by_agent'>;
function RateModal({ rate, brands, platforms, taken, presetBrand, onClose, onSave }: {
  rate: Rate | null; brands: Brand[]; platforms: Platform[]; taken: Set<string>; presetBrand: string | null;
  onClose: () => void; onSave: (v: RateInput) => Promise<void>;
}) {
  const [brandId, setBrandId] = useState(rate?.brand_id ?? presetBrand ?? brands[0]?.id ?? '');
  const [platformId, setPlatformId] = useState(rate?.platform_id ?? '');
  const [discount, setDiscount] = useState(rate ? String(Number(rate.discount_pct)) : '');
  const [fee, setFee] = useState(rate ? String(Number(rate.fee_pct)) : '0');
  const [condition, setCondition] = useState(rate?.condition ?? '');
  const [minValue, setMinValue] = useState(rate?.min_value != null ? String(rate.min_value) : '');
  const [maxValue, setMaxValue] = useState(rate?.max_value != null ? String(rate.max_value) : '');
  const [delivery, setDelivery] = useState<Delivery>(rate?.delivery ?? 'instant');
  const [deliveryNote, setDeliveryNote] = useState(rate?.delivery_note ?? '');
  const [validity, setValidity] = useState(rate?.validity_months != null ? String(rate.validity_months) : '');
  const [url, setUrl] = useState(rate?.url ?? 'https://');
  const [checkedOn, setCheckedOn] = useState(rate?.checked_on ?? today());
  const [busy, setBusy] = useState(false);

  const d = Number(discount), f = Number(fee), mn = num(minValue), mx = num(maxValue), vm = num(validity);
  const free = platforms.filter((p) => rate?.platform_id === p.id || !taken.has(`${brandId}:${p.id}`));
  const problems = [
    !brandId && 'Choose a brand.',
    !platformId && 'Choose a platform.',
    (discount.trim() === '' || !(d >= 0 && d <= 90)) && 'Discount must be between 0 and 90%.',
    !(f >= 0 && f <= 20) && 'Fee must be between 0 and 20%.',
    (mn != null && !(Number.isInteger(mn) && mn > 0)) && 'Smallest card value must be a whole number.',
    (mx != null && !(Number.isInteger(mx) && mx > 0)) && 'Largest card value must be a whole number.',
    (mn != null && mx != null && mn > mx) && 'Smallest card value is more than the largest.',
    (vm != null && !(Number.isInteger(vm) && vm >= 1 && vm <= 120)) && 'Validity must be 1 to 120 months.',
    !isHttps(url) && 'The buying link must start with https://',
    (!checkedOn || checkedOn > today()) && 'The checked date cannot be in the future.',
  ].filter(Boolean) as string[];

  return (
    <Modal title={rate ? 'Edit rate' : 'Add a rate'} onClose={onClose} wide
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={problems.length > 0 || busy} onClick={async () => {
          setBusy(true);
          await onSave({ brand_id: brandId, platform_id: platformId, discount_pct: d, fee_pct: f, condition: text(condition), min_value: mn, max_value: mx, delivery, delivery_note: text(deliveryNote), validity_months: vm, url: url.trim(), checked_on: checkedOn });
          setBusy(false);
        }}>{busy ? 'Saving…' : 'Save'}</Button>
      </>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <div>
          <label className={labelClass} htmlFor="gc-r-brand">Gift card brand</label>
          <select id="gc-r-brand" className={inputClass} value={brandId} disabled={!!rate} onChange={(e) => { setBrandId(e.target.value); setPlatformId(''); }}>
            {brands.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
          </select>
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-platform">Sold on</label>
          <select id="gc-r-platform" className={inputClass} value={platformId} disabled={!!rate} onChange={(e) => setPlatformId(e.target.value)}>
            <option value="">Choose a platform</option>
            {free.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-disc">Discount on face value (%)</label>
          <input id="gc-r-disc" className={inputClass} inputMode="decimal" value={discount} onChange={(e) => setDiscount(e.target.value)} placeholder="e.g. 5" />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-fee">Extra fee the platform adds (%)</label>
          <input id="gc-r-fee" className={inputClass} inputMode="decimal" value={fee} onChange={(e) => setFee(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">Convenience or payment fee. Use 0 if there is none.</p>
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="gc-r-cond">Condition to get this discount (optional)</label>
          <input id="gc-r-cond" className={inputClass} maxLength={160} value={condition} onChange={(e) => setCondition(e.target.value)} placeholder="e.g. Only with a specific bank's card, or only for members" />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-min">Smallest card value (₹, optional)</label>
          <input id="gc-r-min" className={inputClass} inputMode="numeric" value={minValue} onChange={(e) => setMinValue(e.target.value)} />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-max">Largest card value (₹, optional)</label>
          <input id="gc-r-max" className={inputClass} inputMode="numeric" value={maxValue} onChange={(e) => setMaxValue(e.target.value)} />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-del">Delivery</label>
          <select id="gc-r-del" className={inputClass} value={delivery} onChange={(e) => setDelivery(e.target.value as Delivery)}>
            {(Object.keys(DELIVERY) as Delivery[]).map((k) => <option key={k} value={k}>{DELIVERY[k]}</option>)}
          </select>
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-val">Card valid for (months, optional)</label>
          <input id="gc-r-val" className={inputClass} inputMode="numeric" value={validity} onChange={(e) => setValidity(e.target.value)} placeholder="e.g. 12" />
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="gc-r-delnote">Delivery detail (optional)</label>
          <input id="gc-r-delnote" className={inputClass} maxLength={160} value={deliveryNote} onChange={(e) => setDeliveryNote(e.target.value)} placeholder="e.g. Sent by email and SMS. Can take up to 24 hours at peak times." />
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="gc-r-url">Link to buy this card on the platform</label>
          <input id="gc-r-url" className={inputClass} maxLength={500} value={url} onChange={(e) => setUrl(e.target.value)} />
        </div>
        <div>
          <label className={labelClass} htmlFor="gc-r-date">You checked this on</label>
          <input id="gc-r-date" type="date" className={inputClass} max={today()} value={checkedOn} onChange={(e) => setCheckedOn(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">Shown on the site. After {STALE_DAYS} days the rate is marked out of date and is not ranked as cheapest.</p>
        </div>
        <div className="rounded-lg bg-gray-50 px-3 py-2 text-sm text-gray-700">
          <p className="text-xs font-semibold text-gray-500">What the site will show</p>
          <p className="mt-1">A ₹1,000 card costs <b>₹{n(payFor1000({ discount_pct: d || 0, fee_pct: f || 0 }))}</b></p>
        </div>
        {problems.length > 0 && (discount !== '' || url.length > 8) && <p className="text-xs text-red-700 sm:col-span-2">{problems[0]}</p>}
      </div>
    </Modal>
  );
}

const FIELD: Record<keyof Proposal, string> = {
  discount_pct: 'Discount', fee_pct: 'Extra fee', delivery: 'Delivery', min_value: 'Smallest card value', max_value: 'Largest card value', validity_months: 'Valid for', condition: 'Condition',
};
function show(k: keyof Proposal, v: unknown): string {
  if (v == null || v === '') return 'None';
  if (k === 'discount_pct' || k === 'fee_pct') return `${Number(v)}%`;
  if (k === 'delivery') return DELIVERY_SHORT[v as Delivery] ?? String(v);
  if (k === 'min_value' || k === 'max_value') return `₹${n(Number(v))}`;
  if (k === 'validity_months') return `${v} months`;
  return String(v);
}

function ProposalModal({ rate, state, platform, brand, onClose, onApply, onDismiss }: {
  rate: Rate; state: AgentState; platform: string; brand: string; onClose: () => void; onApply: () => Promise<void>; onDismiss: () => Promise<void>;
}) {
  const [busy, setBusy] = useState(false);
  const keys = (Object.keys(state.proposal || {}) as (keyof Proposal)[]).filter((k) => k in FIELD);
  const after = { discount_pct: Number(state.proposal?.discount_pct ?? rate.discount_pct), fee_pct: Number(state.proposal?.fee_pct ?? rate.fee_pct) };
  const act = (work: () => Promise<void>) => async () => { setBusy(true); await work(); setBusy(false); };
  return (
    <Modal title={`What the agent read: ${brand} on ${platform}`} onClose={onClose} wide
      footer={<>
        <Button variant="secondary" onClick={onClose}>Close</Button>
        <Button variant="secondary" disabled={busy} onClick={act(onDismiss)}>Ignore: keep our rate</Button>
        <Button disabled={busy || keys.length === 0} onClick={act(onApply)}>{busy ? 'Saving…' : 'Apply and mark checked today'}</Button>
      </>}>
      <div className="space-y-4">
        <p className="text-sm text-gray-700">The agent read the platform&apos;s page and found a difference too large to publish on its own. Open the page, check it yourself, then apply or ignore.</p>
        <div className="overflow-x-auto rounded-lg border border-gray-200">
          <table className="min-w-full divide-y divide-gray-200">
            <thead className="bg-gray-50"><tr><th className={thClass}>Detail</th><th className={thClass}>On the site now</th><th className={thClass}>Agent read</th></tr></thead>
            <tbody className="divide-y divide-gray-100">
              {keys.map((k) => (
                <tr key={k}><td className={tdClass}>{FIELD[k]}</td><td className={tdClass}>{show(k, rate[k])}</td><td className={`${tdClass} font-semibold text-gray-900`}>{show(k, state.proposal?.[k])}</td></tr>
              ))}
              <tr><td className={tdClass}>₹1,000 card costs</td><td className={tdClass}>₹{n(payFor1000(rate))}</td><td className={`${tdClass} font-semibold text-gray-900`}>₹{n(payFor1000(after))}</td></tr>
            </tbody>
          </table>
        </div>
        {state.note && <p className="rounded-lg bg-gray-50 px-3 py-2 text-sm text-gray-700"><b>Agent&apos;s note:</b> {state.note}</p>}
        <p className="text-sm"><a className="text-blue-600 hover:underline" href={rate.url} target="_blank" rel="noopener noreferrer">Open the platform page</a></p>
      </div>
    </Modal>
  );
}

function ConfirmModal({ title, body, onClose, onConfirm }: { title: string; body: string; onClose: () => void; onConfirm: () => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={title} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button variant="danger" disabled={busy} onClick={async () => { setBusy(true); await onConfirm(); setBusy(false); }}>{busy ? 'Deleting…' : 'Delete'}</Button>
      </>}>
      <p className="text-sm text-gray-700">{body}</p>
    </Modal>
  );
}

type Dialog =
  | { kind: 'brand'; brand: Brand | null }
  | { kind: 'platform'; platform: Platform | null }
  | { kind: 'rate'; rate: Rate | null; brandId: string | null }
  | { kind: 'proposal'; rate: Rate }
  | { kind: 'delete'; table: string; id: string; title: string; body: string };

export function BenefitxGiftCards() {
  const [brands, setBrands] = useState<Brand[]>([]);
  const [platforms, setPlatforms] = useState<Platform[]>([]);
  const [rates, setRates] = useState<Rate[]>([]);
  const [clicks, setClicks] = useState<Clicks>({});
  const [agent, setAgent] = useState<Map<string, AgentState>>(new Map());
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [dialog, setDialog] = useState<Dialog | null>(null);
  const [historyOf, setHistoryOf] = useState<Brand | null>(null);

  const load = useCallback(async () => {
    try {
      const [b, p, r, c, a] = await Promise.all([
        db.from('benefitx_gc_brands').select('*').order('name'),
        db.from('benefitx_gc_platforms').select('*').order('name'),
        db.from('benefitx_gc_rates').select('*'),
        db.rpc('benefitx_admin_gc_clicks'),
        db.from('benefitx_gc_agent_state').select('rate_id,outcome,note,proposal,checked_at'),
      ]);
      check(b.error); check(p.error); check(r.error);
      setBrands(b.data || []); setPlatforms(p.data || []); setRates(r.data || []);
      setClicks(c.error ? {} : c.data || {}); // click totals are extra detail: the screen still loads without them
      // The agent's results are extra detail too.
      setAgent(new Map(((a.error ? [] : a.data || []) as AgentState[]).map((x) => [x.rate_id, x])));
      setLoaded(true);
    } catch (e) { setError((e as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<{ error: { message?: string; code?: string } | null }>) => {
    setError(''); setSuccess('');
    try { check((await work()).error); await load(); setSuccess(done); setDialog(null); }
    catch (e) { setError((e as Error).message); }
  };

  const platformOf = useMemo(() => new Map(platforms.map((p) => [p.id, p])), [platforms]);
  const taken = useMemo(() => new Set(rates.map((r) => `${r.brand_id}:${r.platform_id}`)), [rates]);
  const stale = rates.filter((r) => r.is_active && daysOld(r.checked_on) > STALE_DAYS).length;
  const shown = brands.filter((b) => b.is_active && rates.some((r) => r.brand_id === b.id && r.is_active && platformOf.get(r.platform_id)?.is_active)).length;
  const clicks30 = Object.values(clicks).reduce((s, c) => s + c.d30, 0);
  const toReview = rates.filter((r) => agent.get(r.id)?.proposal).length;
  const unread = rates.filter((r) => r.is_active && agent.get(r.id)?.outcome === 'unreadable').length;
  const byAgent = rates.filter((r) => r.is_active && r.checked_by_agent).length;

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Gift cards"
        subtitle="Compare what each platform charges for a brand's gift card. The site ranks them so people see the cheapest place to buy and how fast it is delivered. BenefitX sells nothing here: people buy on the platform."
        actions={<>
          <Button variant="secondary" onClick={() => setDialog({ kind: 'platform', platform: null })}>Add platform</Button>
          <Button variant="secondary" onClick={() => setDialog({ kind: 'brand', brand: null })}>Add brand</Button>
          <Button disabled={brands.length === 0 || platforms.length === 0} onClick={() => setDialog({ kind: 'rate', rate: null, brandId: null })}>Add rate</Button>
        </>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      {!loaded ? (!error && <p className="text-sm text-gray-500">Loading…</p>) : (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label="Brands on the site" value={n(shown)} sub={`${n(brands.length)} added`} />
            <Stat label="Rates" value={n(rates.filter((r) => r.is_active).length)} sub={`${n(byAgent)} kept current by the agent`} />
            <Stat label="Agent needs you" value={n(toReview + unread)} sub={`${n(toReview)} to review, ${n(unread)} it could not read, ${n(stale)} out of date`} />
            <Stat label="Clicks to platforms" value={n(clicks30)} sub="Last 30 days" />
          </div>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Rates by brand</h3>
              <p className="text-xs text-gray-500">Enter only what you have seen on the platform yourself. The agent re-reads each platform page about once a day: it confirms or makes small updates itself, and asks you about big changes or pages it cannot read.</p>
            </div>
            {brands.length === 0 ? (
              <EmptyState title="No gift card brands yet" body="Add a platform and a brand, then add the rate each platform charges." />
            ) : brands.map((b) => {
              const rows = rates.filter((r) => r.brand_id === b.id).sort((x, y) => payFor1000(x) - payFor1000(y));
              const best = rows.find((r) => r.is_active && daysOld(r.checked_on) <= STALE_DAYS && platformOf.get(r.platform_id)?.is_active);
              return (
                <div key={b.id} className="border-b border-gray-100 last:border-b-0">
                  <div className="flex flex-wrap items-center gap-2 bg-gray-50 px-4 py-2.5">
                    <p className="font-semibold text-gray-900">{b.name}</p>
                    <Chip>{GC_CATEGORY_LABEL[b.category] ?? b.category}</Chip>
                    <Chip>/gift-cards/{b.slug}</Chip>
                    {!b.is_active && <Chip tone="gray">Hidden</Chip>}
                    {b.is_active && !best && <Chip tone="amber" title="A brand shows on the site once it has a rate on a visible platform.">Not on the site: no current rate</Chip>}
                    <div className="ml-auto">
                      <Kebab label={`Actions for ${b.name}`} items={[
                        { label: 'Add a rate…', onSelect: () => setDialog({ kind: 'rate', rate: null, brandId: b.id }) },
                        { label: 'Edit brand…', onSelect: () => setDialog({ kind: 'brand', brand: b }) },
                        { label: 'Price history…', onSelect: () => setHistoryOf(b) },
                        { label: b.is_active ? 'Hide from the site' : 'Show on the site', onSelect: () => run(b.is_active ? 'Brand hidden.' : 'Brand shown.', () => db.from('benefitx_gc_brands').update({ is_active: !b.is_active }).eq('id', b.id)) },
                        { label: 'Delete brand…', danger: true, onSelect: () => setDialog({ kind: 'delete', table: 'benefitx_gc_brands', id: b.id, title: `Delete ${b.name}`, body: 'This also deletes its rates and their click counts. It cannot be undone. To keep the history, hide the brand instead.' }) },
                      ]} />
                    </div>
                  </div>
                  {rows.length === 0 ? <p className="px-4 py-3 text-sm text-gray-500">No rates yet.</p> : (
                    <div className="overflow-x-auto">
                      <table className="min-w-full divide-y divide-gray-100">
                        <thead>
                          <tr>
                            <th className={thClass}>Platform</th>
                            <th className={`${thClass} text-right`}>₹1,000 card costs</th>
                            <th className={thClass}>Delivery</th>
                            <th className={thClass}>Checked</th>
                            <th className={`${thClass} text-right`}>Clicks (30 days)</th>
                            <th className={thClass}><span className="sr-only">Actions</span></th>
                          </tr>
                        </thead>
                        <tbody className="divide-y divide-gray-100">
                          {rows.map((r) => {
                            const p = platformOf.get(r.platform_id);
                            const age = daysOld(r.checked_on);
                            const st = agent.get(r.id);
                            return (
                              <tr key={r.id} className={r.is_active ? '' : 'opacity-60'}>
                                <td className={`${tdClass} min-w-[14rem]`}>
                                  <p className="font-medium text-gray-900">{p?.name ?? 'Platform removed'}</p>
                                  <div className="mt-1 flex flex-wrap gap-1">
                                    {best?.id === r.id && <Chip tone="green">Cheapest</Chip>}
                                    {!r.is_active && <Chip tone="gray">Hidden</Chip>}
                                    {p && !p.is_active && <Chip tone="gray">Platform hidden</Chip>}
                                    {r.condition && <Chip tone="amber" title={r.condition}>Condition: {r.condition.length > 40 ? `${r.condition.slice(0, 40)}…` : r.condition}</Chip>}
                                    {(r.min_value || r.max_value) && <Chip>₹{n(r.min_value ?? 0)} to {r.max_value ? `₹${n(r.max_value)}` : 'any'}</Chip>}
                                    {r.validity_months && <Chip>Valid {r.validity_months} months</Chip>}
                                  </div>
                                </td>
                                <td className={`${tdClass} text-right`}>
                                  <p className="font-semibold text-gray-900">₹{n(payFor1000(r))}</p>
                                  <p className="text-xs text-gray-500">{Number(r.discount_pct)}% off{Number(r.fee_pct) > 0 ? `, ${Number(r.fee_pct)}% fee` : ''}</p>
                                </td>
                                <td className={tdClass}>{DELIVERY_SHORT[r.delivery]}{r.delivery_note && <p className="max-w-[16rem] text-xs text-gray-500">{r.delivery_note}</p>}</td>
                                <td className={tdClass}>
                                  {formatDate(r.checked_on)}
                                  <div className="mt-1 flex flex-wrap gap-1">
                                    {age > STALE_DAYS ? <Chip tone="red">Out of date</Chip> : age > STALE_DAYS - 7 ? <Chip tone="amber">Re-check soon</Chip> : null}
                                    {r.checked_by_agent ? <Chip tone="blue" title="The agent read the platform page and confirmed or updated this rate.">By the agent</Chip> : <Chip title="A person on the team checked this rate.">By the team</Chip>}
                                    {st?.proposal && <Chip tone="amber" title={st.note ?? undefined}>Agent found a change</Chip>}
                                    {!st?.proposal && st?.outcome === 'unreadable' && <Chip tone="red" title={st.note ?? undefined}>Agent could not read it</Chip>}
                                    {!st?.proposal && st?.outcome === 'partial' && <Chip title={st.note ?? undefined}>Agent check not finished</Chip>}
                                  </div>
                                  {!st?.proposal && st?.outcome === 'unreadable' && st.note && <p className="mt-1 max-w-[16rem] text-xs text-gray-500">{st.note}</p>}
                                </td>
                                <td className={`${tdClass} text-right`}>{n(clicks[r.id]?.d30)}</td>
                                <td className={`${tdClass} text-right`}>
                                  <Kebab label={`Actions for ${p?.name ?? 'rate'}`} items={[
                                    ...(st?.proposal ? [{ label: 'Review what the agent read…', onSelect: () => setDialog({ kind: 'proposal', rate: r }) }] : []),
                                    { label: 'Still correct: mark checked today', onSelect: () => run('Marked as checked today.', () => db.from('benefitx_gc_rates').update({ checked_on: today() }).eq('id', r.id)) },
                                    { label: 'Edit rate…', onSelect: () => setDialog({ kind: 'rate', rate: r, brandId: b.id }) },
                                    { label: r.is_active ? 'Hide from the site' : 'Show on the site', onSelect: () => run(r.is_active ? 'Rate hidden.' : 'Rate shown.', () => db.from('benefitx_gc_rates').update({ is_active: !r.is_active }).eq('id', r.id)) },
                                    { label: 'Delete rate…', danger: true, onSelect: () => setDialog({ kind: 'delete', table: 'benefitx_gc_rates', id: r.id, title: 'Delete this rate', body: 'The rate and its click count are deleted. It cannot be undone.' }) },
                                  ]} />
                                </td>
                              </tr>
                            );
                          })}
                        </tbody>
                      </table>
                    </div>
                  )}
                </div>
              );
            })}
          </Card>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Platforms</h3>
              <p className="text-xs text-gray-500">The sites and apps that sell gift cards.</p>
            </div>
            {platforms.length === 0 ? <EmptyState title="No platforms yet" body="Add the sites and apps you want to compare." /> : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50"><tr><th className={thClass}>Platform</th><th className={thClass}>Website</th><th className={`${thClass} text-right`}>Rates</th><th className={thClass}><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody className="divide-y divide-gray-100">
                    {platforms.map((p) => (
                      <tr key={p.id}>
                        <td className={tdClass}>
                          <p className="font-medium text-gray-900">{p.name}</p>
                          <div className="mt-1 flex flex-wrap gap-1">{!p.is_active && <Chip tone="gray">Hidden</Chip>}{p.note && <Chip title={p.note}>{p.note.length > 50 ? `${p.note.slice(0, 50)}…` : p.note}</Chip>}</div>
                        </td>
                        <td className={`${tdClass} break-all text-xs`}>{p.url}</td>
                        <td className={`${tdClass} text-right`}>{n(rates.filter((r) => r.platform_id === p.id).length)}</td>
                        <td className={`${tdClass} text-right`}>
                          <Kebab label={`Actions for ${p.name}`} items={[
                            { label: 'Edit platform…', onSelect: () => setDialog({ kind: 'platform', platform: p }) },
                            { label: p.is_active ? 'Hide from the site' : 'Show on the site', onSelect: () => run(p.is_active ? 'Platform hidden.' : 'Platform shown.', () => db.from('benefitx_gc_platforms').update({ is_active: !p.is_active }).eq('id', p.id)) },
                            { label: 'Delete platform…', danger: true, onSelect: () => setDialog({ kind: 'delete', table: 'benefitx_gc_platforms', id: p.id, title: `Delete ${p.name}`, body: 'This also deletes every rate on this platform. It cannot be undone. To keep the history, hide the platform instead.' }) },
                          ]} />
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Card>
        </>
      )}

      {dialog?.kind === 'brand' && <BrandModal brand={dialog.brand} onClose={() => setDialog(null)}
        onSave={(v) => run('Brand saved.', () => dialog.brand
          ? db.from('benefitx_gc_brands').update({ name: v.name, category: v.category, about: v.about, where_used: v.where_used }).eq('id', dialog.brand.id)
          : db.from('benefitx_gc_brands').insert(v))} />}
      {dialog?.kind === 'platform' && <PlatformModal platform={dialog.platform} onClose={() => setDialog(null)}
        onSave={(v) => run('Platform saved.', () => dialog.platform
          ? db.from('benefitx_gc_platforms').update({ name: v.name, url: v.url, note: v.note }).eq('id', dialog.platform.id)
          : db.from('benefitx_gc_platforms').insert(v))} />}
      {dialog?.kind === 'rate' && <RateModal rate={dialog.rate} brands={brands} platforms={platforms} taken={taken} presetBrand={dialog.brandId} onClose={() => setDialog(null)}
        onSave={(v) => run('Rate saved.', () => dialog.rate
          ? db.from('benefitx_gc_rates').update(v).eq('id', dialog.rate.id)
          : db.from('benefitx_gc_rates').insert(v))} />}
      {dialog?.kind === 'proposal' && agent.get(dialog.rate.id) && (() => {
        const rate = dialog.rate, st = agent.get(rate.id)!;
        const clear = () => db.from('benefitx_gc_agent_state').update({ proposal: null, outcome: null, note: null }).eq('rate_id', rate.id);
        return <ProposalModal rate={rate} state={st} platform={platformOf.get(rate.platform_id)?.name ?? 'platform'} brand={brands.find((b) => b.id === rate.brand_id)?.name ?? 'Gift card'}
          onClose={() => setDialog(null)}
          onDismiss={() => run("Ignored. The rate is unchanged.", clear)}
          onApply={() => run("Applied and marked as checked today.", async () => {
            const res = await db.from('benefitx_gc_rates').update({ ...st.proposal, checked_on: today() }).eq('id', rate.id);
            return res.error ? res : clear();
          })} />;
      })()}
      {dialog?.kind === 'delete' && <ConfirmModal title={dialog.title} body={dialog.body} onClose={() => setDialog(null)}
        onConfirm={() => run('Deleted.', () => db.from(dialog.table).delete().eq('id', dialog.id))} />}
      {historyOf && <Modal wide title={`${historyOf.name}: price history`} onClose={() => setHistoryOf(null)}><GcHistoryView brandId={historyOf.id} brandName={historyOf.name} /></Modal>}
    </BenefitxLayout>
  );
}
