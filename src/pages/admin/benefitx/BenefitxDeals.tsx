import { useCallback, useEffect, useMemo, useState } from 'react';
import { Plus } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import {
  CATEGORIES, CATEGORY_LABEL, CHECK_WINDOW_DAYS, DISCOUNT_LABEL, PAYMENT_LABEL,
  deleteBankOffer, deleteSale, fetchBankOffers, fetchListings, fetchPublicReport, fetchSales, formatDate, isCheckFresh,
  saveBankOffer, saveSale, setBankOffer, setSaleListings, setSaleLive, slugify, todayIST,
  type BankOfferInput, type BankOfferRow, type Category, type DiscountKind, type Listing, type PaymentType, type PublicReport, type SaleRow,
} from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const saleState = (s: SaleRow, today: string) => (today < s.starts_on ? 'upcoming' : today > s.ends_on ? 'ended' : 'on');
const STATE_CHIP = { on: ['green', 'On now'], upcoming: ['amber', 'Coming up'], ended: ['gray', 'Ended'] } as const;
const rs = (n: number) => `₹${Number(n).toLocaleString('en-IN')}`;
const benefit = (b: BankOfferRow) =>
  b.discount_kind === 'percent' ? `${Number(b.discount_value)}% instant`
  : b.discount_kind === 'flat' ? `${rs(b.discount_value)} instant`
  : b.discount_kind === 'cashback_percent' ? `${Number(b.discount_value)}% cashback` : `${rs(b.discount_value)} cashback`;

export function BenefitxDeals() {
  const [sales, setSales] = useState<SaleRow[]>([]);
  const [bank, setBank] = useState<BankOfferRow[]>([]);
  const [listings, setListings] = useState<Listing[]>([]);
  const [report, setReport] = useState<PublicReport | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [editSale, setEditSale] = useState<SaleRow | 'new' | null>(null);
  const [pickFor, setPickFor] = useState<SaleRow | null>(null);
  const [editBank, setEditBank] = useState<BankOfferRow | 'new' | null>(null);
  const today = todayIST();

  const load = useCallback(async () => {
    try {
      const [s, b, l, r] = await Promise.all([fetchSales(), fetchBankOffers(), fetchListings(), fetchPublicReport(30)]);
      setSales(s); setBank(b); setListings(l); setReport(r);
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setLoading(false);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const listingById = useMemo(() => new Map(listings.map((l) => [l.id, l])), [listings]);
  const publicLive = listings.filter((l) => l.audience === 'public' && l.status === 'live');
  const reveals = publicLive.reduce((n, l) => n + (report?.reveals[l.id] || 0), 0);
  const clicks = Object.values(report?.bank_clicks || {}).reduce((a, b) => a + b, 0);

  const run = async (done: string, work: () => Promise<void>) => {
    setError(''); setSuccess('');
    try { await work(); await load(); setSuccess(done); } catch (err) { setError((err as Error).message); }
  };

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Deals"
        subtitle="Offers open to everyone, sale events and bank or card offers. Each shows on the site only while live and checked in the last 30 days."
        actions={<div className="flex gap-2">
          <Button size="sm" variant="secondary" onClick={() => setEditSale('new')}><Plus className="w-4 h-4 mr-1.5" />Add sale</Button>
          <Button size="sm" onClick={() => setEditBank('new')}><Plus className="w-4 h-4 mr-1.5" />Add bank offer</Button>
        </div>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-4 grid grid-cols-2 gap-3 md:grid-cols-4">
        {[
          ['Offers open to everyone', `${publicLive.length} live`, 'Set an offer to "Everyone" in Listings'],
          ['Codes shown, 30 days', String(reveals), 'Presses of Show code on those offers'],
          ['Sales on the site', String(sales.filter((s) => s.is_live && saleState(s, today) !== 'ended').length), `${sales.length} in all`],
          ['Bank offer clicks, 30 days', String(clicks), `${bank.filter((b) => b.status === 'live').length} bank offers live`],
        ].map(([k, v, h]) => (
          <Card key={k}><p className="text-xs text-gray-500">{k}</p><p className="mt-1 text-xl font-bold text-gray-900">{v}</p><p className="mt-0.5 text-xs text-gray-500">{h}</p></Card>
        ))}
      </div>

      <h2 className="mb-2 mt-6 text-sm font-bold text-gray-900">Sales</h2>
      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : sales.length === 0 ? (
          <EmptyState title="No sales yet" body="Add a sale event with its dates, then pick the live offers and bank offers that belong to it. It gets its own page at /sales/…" action={<Button size="sm" onClick={() => setEditSale('new')}><Plus className="w-4 h-4 mr-1.5" />Add sale</Button>} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Sale</th><th className={thClass}>Dates</th><th className={thClass}>Offers</th><th className={thClass}>On the site</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {sales.map((s) => {
                  const st = saleState(s, today);
                  const notLive = s.listing_ids.filter((id) => listingById.get(id)?.status !== 'live').length;
                  const bankN = bank.filter((b) => b.sale_id === s.id).length;
                  return (
                    <tr key={s.id}>
                      <td className={tdClass}><p className="font-semibold text-gray-900">{s.name}</p><p className="text-xs text-gray-500">/sales/{s.slug}</p></td>
                      <td className={tdClass}>
                        <p>{formatDate(s.starts_on)} – {formatDate(s.ends_on)}</p>
                        <div className="mt-1"><Chip tone={STATE_CHIP[st][0]}>{STATE_CHIP[st][1]}</Chip></div>
                      </td>
                      <td className={tdClass}>
                        <div className="flex max-w-xs flex-wrap gap-1">
                          <Chip>{s.listing_ids.length} offer{s.listing_ids.length === 1 ? '' : 's'}</Chip>
                          {bankN > 0 && <Chip tone="blue">{bankN} bank offer{bankN === 1 ? '' : 's'}</Chip>}
                          {notLive > 0 && <Chip tone="amber" title="Only live offers appear on the sale page">{notLive} not live</Chip>}
                        </div>
                      </td>
                      <td className={tdClass}><Chip tone={s.is_live ? 'green' : 'gray'}>{s.is_live ? 'Shown' : 'Draft'}</Chip></td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab label={`Actions for ${s.name}`} items={[
                          { label: 'Edit…', onSelect: () => setEditSale(s) },
                          { label: 'Pick offers…', onSelect: () => setPickFor(s) },
                          { label: s.is_live ? 'Hide from the site' : 'Show on the site', onSelect: () => run(`${s.name} is now ${s.is_live ? 'hidden' : 'shown'}.`, () => setSaleLive(s.id, !s.is_live)) },
                          { label: 'Delete', danger: true, onSelect: () => { if (window.confirm(`Delete ${s.name}? Its page goes away; its offers stay.`)) run(`${s.name} deleted.`, () => deleteSale(s.id)); } },
                        ]} />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      <h2 className="mb-2 mt-8 text-sm font-bold text-gray-900">Bank and card offers</h2>
      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : bank.length === 0 ? (
          <EmptyState title="No bank offers yet" body="Add a payment offer from the bank's or brand's own page, with its link. Check it there before making it live." action={<Button size="sm" onClick={() => setEditBank('new')}><Plus className="w-4 h-4 mr-1.5" />Add bank offer</Button>} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Offer</th><th className={thClass}>Benefit</th><th className={thClass}>Valid</th><th className={thClass}>Checked</th><th className={thClass}>Status</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {bank.map((b) => {
                  const fresh = isCheckFresh(b.verified_on);
                  const ended = !!b.valid_until && b.valid_until < today;
                  const sale = sales.find((s) => s.id === b.sale_id);
                  const n = report?.bank_clicks[b.id] || 0;
                  return (
                    <tr key={b.id}>
                      <td className={tdClass}>
                        <p className="font-semibold text-gray-900">{b.bank} · {b.brand_name}</p>
                        <p className="max-w-xs whitespace-normal text-xs text-gray-600">{b.title}</p>
                        <div className="mt-1 flex max-w-xs flex-wrap gap-1">
                          <Chip>{PAYMENT_LABEL[b.payment_type]}{b.card_name ? ` · ${b.card_name}` : ''}</Chip>
                          {sale && <Chip tone="teal">{sale.name}</Chip>}
                          {n > 0 && <Chip tone="blue" title="Clicks to the bank's or brand's page, last 30 days">{n} click{n === 1 ? '' : 's'}</Chip>}
                        </div>
                      </td>
                      <td className={tdClass}>
                        <p>{benefit(b)}</p>
                        <p className="text-xs text-gray-500">{b.max_discount ? `up to ${rs(b.max_discount)}` : 'no cap given'}{b.min_spend ? ` · min ${rs(b.min_spend)}` : ''}</p>
                      </td>
                      <td className={tdClass}>
                        <p>{b.valid_from ? formatDate(b.valid_from) : 'Now'} – {b.valid_until ? formatDate(b.valid_until) : 'no end'}</p>
                        {ended && <Chip tone="red">Ended</Chip>}
                      </td>
                      <td className={tdClass}>
                        {b.verified_on ? <><p className={fresh ? '' : 'text-amber-700'}>{formatDate(b.verified_on)}</p><p className="text-xs text-gray-500">by {(b.verified_by || 'team').split('@')[0]}</p></> : <Chip tone="amber">Not checked</Chip>}
                        {b.verified_on && !fresh && <Chip tone="amber">Older than {CHECK_WINDOW_DAYS} days: hidden</Chip>}
                      </td>
                      <td className={tdClass}><Chip tone={b.status === 'live' ? (fresh && !ended ? 'green' : 'amber') : 'gray'}>{b.status === 'live' ? (fresh && !ended ? 'Live' : 'Live, hidden') : b.status === 'draft' ? 'Draft' : 'Paused'}</Chip></td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab label={`Actions for ${b.title}`} items={[
                          { label: 'Edit…', onSelect: () => setEditBank(b) },
                          { label: 'Open their page', onSelect: () => window.open(b.source_url, '_blank', 'noopener,noreferrer') },
                          { label: 'Mark checked today', onSelect: () => run(`${b.title} marked as checked today.`, () => setBankOffer(b.id, { verified_on: today })) },
                          b.status === 'live'
                            ? { label: 'Pause', onSelect: () => run(`${b.title} paused.`, () => setBankOffer(b.id, { status: 'paused' })) }
                            : { label: 'Make live', disabled: !fresh || ended, hint: ended ? 'It has ended' : !fresh ? 'Check it on their page first' : undefined, onSelect: () => run(`${b.title} is live.`, () => setBankOffer(b.id, { status: 'live' })) },
                          { label: 'Delete', danger: true, onSelect: () => { if (window.confirm(`Delete "${b.title}"? This cannot be undone.`)) run('Bank offer deleted.', () => deleteBankOffer(b.id)); } },
                        ]} />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {editSale && <SaleModal sale={editSale === 'new' ? null : editSale} onClose={() => setEditSale(null)} onSaved={async (name) => { setEditSale(null); await load(); setSuccess(`${name} saved. Use "Pick offers…" to add its offers, then show it on the site.`); }} />}
      {pickFor && <PickOffersModal sale={pickFor} listings={listings} onClose={() => setPickFor(null)} onSaved={async (n) => { const name = pickFor.name; setPickFor(null); await load(); setSuccess(`${name} now has ${n} offer${n === 1 ? '' : 's'}.`); }} />}
      {editBank && <BankModal offer={editBank === 'new' ? null : editBank} sales={sales} onClose={() => setEditBank(null)} onSaved={async (t) => { setEditBank(null); await load(); setSuccess(`${t} saved.`); }} />}
    </BenefitxLayout>
  );
}

function SaleModal({ sale, onClose, onSaved }: { sale: SaleRow | null; onClose: () => void; onSaved: (name: string) => void }) {
  const [name, setName] = useState(sale?.name || '');
  const [slug, setSlug] = useState(sale?.slug || '');
  const [touched, setTouched] = useState(!!sale);
  const [starts, setStarts] = useState(sale?.starts_on || todayIST());
  const [ends, setEnds] = useState(sale?.ends_on || todayIST());
  const [summary, setSummary] = useState(sale?.summary || '');
  const [details, setDetails] = useState(sale?.details || '');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const finalSlug = touched ? slug : slugify(name);
  const valid = name.trim().length >= 3 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(finalSlug) && !!starts && !!ends && ends >= starts;
  const save = async () => {
    setSaving(true); setError('');
    try {
      await saveSale(sale?.id || null, { name: name.trim(), slug: finalSlug, starts_on: starts, ends_on: ends, summary: summary.trim() || null, details: details.trim() || null });
      onSaved(name.trim());
    } catch (e) {
      const m = (e as Error).message;
      setError(m.includes('slug_key') ? 'Another sale already uses that page address.' : m.includes('check') ? 'A sale can last at most 120 days, and must end on or after its start.' : m);
      setSaving(false);
    }
  };
  return (
    <Modal title={sale ? `Edit ${sale.name}` : 'Add sale'} onClose={onClose} footer={<><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} isLoading={saving} disabled={!valid}>Save</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <div className="space-y-4">
        <div><label className={labelClass} htmlFor="bx-s-name">Sale name</label><input id="bx-s-name" className={inputClass} maxLength={100} value={name} onChange={(e) => setName(e.target.value)} placeholder="Big Festive Sale 2027" autoFocus /></div>
        <div>
          <label className={labelClass} htmlFor="bx-s-slug">Page address</label>
          <div className="flex items-center"><span className="rounded-l-lg border border-r-0 border-gray-300 bg-gray-50 px-2 py-2 text-xs text-gray-500">/sales/</span>
            <input id="bx-s-slug" className={`${inputClass} rounded-l-none`} value={finalSlug} onChange={(e) => { setTouched(true); setSlug(e.target.value.toLowerCase()); }} /></div>
          {sale && <p className="mt-1 text-xs text-amber-700">Changing this breaks links to the old address.</p>}
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div><label className={labelClass} htmlFor="bx-s-start">Starts</label><input id="bx-s-start" type="date" className={inputClass} value={starts} onChange={(e) => setStarts(e.target.value)} /></div>
          <div><label className={labelClass} htmlFor="bx-s-end">Ends</label><input id="bx-s-end" type="date" className={inputClass} value={ends} onChange={(e) => setEnds(e.target.value)} /></div>
        </div>
        <p className="-mt-2 text-xs text-gray-500">Use the dates the brands have announced. The page says brands can change them.</p>
        <div><label className={labelClass} htmlFor="bx-s-sum">One-line summary (optional)</label><input id="bx-s-sum" className={inputClass} maxLength={300} value={summary} onChange={(e) => setSummary(e.target.value)} placeholder="Fashion and electronics brands, with extra bank card discounts" /></div>
        <div><label className={labelClass} htmlFor="bx-s-det">More about the sale (optional)</label><textarea id="bx-s-det" rows={4} className={inputClass} maxLength={4000} value={details} onChange={(e) => setDetails(e.target.value)} /></div>
      </div>
    </Modal>
  );
}

function PickOffersModal({ sale, listings, onClose, onSaved }: { sale: SaleRow; listings: Listing[]; onClose: () => void; onSaved: (n: number) => void }) {
  const [picked, setPicked] = useState<string[]>(sale.listing_ids);
  const [q, setQ] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const choices = listings.filter((l) => ['live', 'approved', 'paused'].includes(l.status) || picked.includes(l.id))
    .filter((l) => !q.trim() || (l.offer?.title || '').toLowerCase().includes(q.trim().toLowerCase()) || (l.offer?.ownerName || '').toLowerCase().includes(q.trim().toLowerCase()));
  const toggle = (id: string) => setPicked((p) => (p.includes(id) ? p.filter((x) => x !== id) : [...p, id]));
  return (
    <Modal title={`Offers in ${sale.name}`} onClose={onClose} wide footer={<><span className="mr-auto text-xs text-gray-500">{picked.length} picked</span><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button>
      <Button size="sm" isLoading={saving} onClick={async () => { setSaving(true); setError(''); try { await setSaleListings(sale.id, sale.listing_ids, picked); onSaved(picked.length); } catch (e) { setError((e as Error).message); setSaving(false); } }}>Save</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="mb-3 text-xs text-gray-600">Only live offers appear on the sale page. Offers for employees stay locked behind a work email; offers open to everyone show their code.</p>
      <input className={`${inputClass} mb-3`} placeholder="Search offers" value={q} onChange={(e) => setQ(e.target.value)} />
      {choices.length === 0 ? <p className="text-sm text-gray-500">No offers to pick. Add and approve them in Listings first.</p> : (
        <ul className="divide-y divide-gray-100">
          {choices.map((l) => (
            <li key={l.id} className="flex items-start gap-3 py-2">
              <input type="checkbox" className="mt-1" id={`bx-pick-${l.id}`} checked={picked.includes(l.id)} onChange={() => toggle(l.id)} />
              <label htmlFor={`bx-pick-${l.id}`} className="flex-1 cursor-pointer">
                <span className="text-sm font-medium text-gray-900">{l.offer?.title || 'Offer'}</span>
                <span className="ml-2 inline-flex flex-wrap gap-1 align-middle">
                  {l.offer?.ownerName && <Chip tone="teal">{l.offer.ownerName}</Chip>}
                  <Chip tone={l.audience === 'public' ? 'gray' : 'blue'}>{l.audience === 'public' ? 'Everyone' : 'Employees'}</Chip>
                  <Chip tone={l.status === 'live' ? 'green' : 'amber'}>{l.status === 'live' ? 'Live' : `Not live (${l.status})`}</Chip>
                </span>
              </label>
            </li>
          ))}
        </ul>
      )}
    </Modal>
  );
}

const BLANK: BankOfferInput = {
  bank: '', payment_type: 'credit_card', card_name: null, brand_name: '', category: 'shopping', title: '', discount_kind: 'percent', discount_value: 10,
  max_discount: null, min_spend: null, valid_from: null, valid_until: null, how_to: null, terms: null, source_url: '', sale_id: null, verified_on: null,
};

function BankModal({ offer, sales, onClose, onSaved }: { offer: BankOfferRow | null; sales: SaleRow[]; onClose: () => void; onSaved: (title: string) => void }) {
  const [f, setF] = useState<BankOfferInput>(() => {
    if (!offer) return BLANK;
    const { id: _i, status: _s, verified_by: _v, ...rest } = offer;
    void _i; void _s; void _v;
    return rest;
  });
  const [checkedNow, setCheckedNow] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const set = <K extends keyof BankOfferInput>(k: K, v: BankOfferInput[K]) => setF((x) => ({ ...x, [k]: v }));
  const num = (v: string) => (v.trim() === '' ? null : Number(v));
  const pct = f.discount_kind === 'percent' || f.discount_kind === 'cashback_percent';
  const urlOk = /^https:\/\/[^\s/]+\.[^\s]+$/.test(f.source_url.trim());
  const valid = f.bank.trim().length >= 2 && f.brand_name.trim().length >= 2 && f.title.trim().length >= 5 && urlOk
    && f.discount_value > 0 && (!pct || f.discount_value <= 100) && (!f.valid_from || !f.valid_until || f.valid_until >= f.valid_from);
  const save = async () => {
    setSaving(true); setError('');
    try {
      await saveBankOffer(offer?.id || null, {
        ...f, bank: f.bank.trim(), brand_name: f.brand_name.trim(), title: f.title.trim(), source_url: f.source_url.trim(),
        card_name: f.card_name?.trim() || null, how_to: f.how_to?.trim() || null, terms: f.terms?.trim() || null,
        verified_on: checkedNow ? todayIST() : f.verified_on,
      });
      onSaved(f.title.trim());
    } catch (e) { setError((e as Error).message); setSaving(false); }
  };
  return (
    <Modal title={offer ? 'Edit bank offer' : 'Add bank offer'} onClose={onClose} wide footer={<><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} isLoading={saving} disabled={!valid}>Save</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="mb-3 text-xs text-gray-600">Copy the details from the bank&apos;s or brand&apos;s own page. It is saved as a draft (or keeps its status); make it live from the list once checked.</p>
      <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
        <div><label className={labelClass} htmlFor="bx-b-bank">Bank</label><input id="bx-b-bank" className={inputClass} maxLength={60} value={f.bank} onChange={(e) => set('bank', e.target.value)} placeholder="Bank name" autoFocus /></div>
        <div><label className={labelClass} htmlFor="bx-b-brand">Brand</label><input id="bx-b-brand" className={inputClass} maxLength={80} value={f.brand_name} onChange={(e) => set('brand_name', e.target.value)} placeholder="Where it applies" /></div>
        <div><label className={labelClass} htmlFor="bx-b-pay">Paid with</label>
          <select id="bx-b-pay" className={inputClass} value={f.payment_type} onChange={(e) => set('payment_type', e.target.value as PaymentType)}>{(Object.keys(PAYMENT_LABEL) as PaymentType[]).map((k) => <option key={k} value={k}>{PAYMENT_LABEL[k]}</option>)}</select></div>
        <div><label className={labelClass} htmlFor="bx-b-card">Card or variant (optional)</label><input id="bx-b-card" className={inputClass} maxLength={80} value={f.card_name || ''} onChange={(e) => set('card_name', e.target.value)} placeholder="e.g. all credit cards" /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-b-title">Title</label><input id="bx-b-title" className={inputClass} maxLength={140} value={f.title} onChange={(e) => set('title', e.target.value)} placeholder="10% instant discount with … credit cards" /></div>
        <div><label className={labelClass} htmlFor="bx-b-kind">Benefit</label>
          <div className="flex gap-2">
            <input id="bx-b-val" type="number" min={0} step="0.01" className={`${inputClass} w-28`} value={f.discount_value} onChange={(e) => set('discount_value', Number(e.target.value))} aria-label="Amount" />
            <select id="bx-b-kind" className={inputClass} value={f.discount_kind} onChange={(e) => set('discount_kind', e.target.value as DiscountKind)}>{(Object.keys(DISCOUNT_LABEL) as DiscountKind[]).map((k) => <option key={k} value={k}>{DISCOUNT_LABEL[k]}</option>)}</select>
          </div></div>
        <div><label className={labelClass} htmlFor="bx-b-cat">Category</label>
          <select id="bx-b-cat" className={inputClass} value={f.category} onChange={(e) => set('category', e.target.value as Category)}>{CATEGORIES.map((c) => <option key={c} value={c}>{CATEGORY_LABEL[c]}</option>)}</select></div>
        <div><label className={labelClass} htmlFor="bx-b-max">Maximum discount, ₹ (optional)</label><input id="bx-b-max" type="number" min={1} className={inputClass} value={f.max_discount ?? ''} onChange={(e) => set('max_discount', num(e.target.value))} /></div>
        <div><label className={labelClass} htmlFor="bx-b-min">Minimum spend, ₹ (optional)</label><input id="bx-b-min" type="number" min={0} className={inputClass} value={f.min_spend ?? ''} onChange={(e) => set('min_spend', num(e.target.value))} /></div>
        <div><label className={labelClass} htmlFor="bx-b-from">Valid from (optional)</label><input id="bx-b-from" type="date" className={inputClass} value={f.valid_from || ''} onChange={(e) => set('valid_from', e.target.value || null)} /></div>
        <div><label className={labelClass} htmlFor="bx-b-until">Valid till (optional)</label><input id="bx-b-until" type="date" className={inputClass} value={f.valid_until || ''} onChange={(e) => set('valid_until', e.target.value || null)} /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-b-url">Link to the bank&apos;s or brand&apos;s page</label><input id="bx-b-url" className={inputClass} maxLength={500} value={f.source_url} onChange={(e) => set('source_url', e.target.value)} placeholder="https://…" />
          {f.source_url && !urlOk && <p className="mt-1 text-xs text-red-600">Use the full https:// address.</p>}</div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-b-how">How to get it (optional)</label><textarea id="bx-b-how" rows={2} className={inputClass} maxLength={1000} value={f.how_to || ''} onChange={(e) => set('how_to', e.target.value)} /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-b-terms">Terms (optional)</label><textarea id="bx-b-terms" rows={3} className={inputClass} maxLength={4000} value={f.terms || ''} onChange={(e) => set('terms', e.target.value)} /></div>
        <div><label className={labelClass} htmlFor="bx-b-sale">Part of a sale (optional)</label>
          <select id="bx-b-sale" className={inputClass} value={f.sale_id || ''} onChange={(e) => set('sale_id', e.target.value || null)}><option value="">None</option>{sales.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></div>
        <label className="flex items-center gap-2 self-end pb-2 text-sm text-gray-700"><input type="checkbox" checked={checkedNow} onChange={(e) => setCheckedNow(e.target.checked)} />I checked this on their page today</label>
      </div>
    </Modal>
  );
}
