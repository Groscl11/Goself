import { useCallback, useEffect, useMemo, useState } from 'react';
import { Plus, Search } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import {
  AUDIENCES, CATEGORIES, REWARD_TYPES, fetchBrandChoices, fetchOffers, saveOffer, setOffer,
  type Offer, type OfferInput, type OfferStatus,
} from './managersApi';
import { formatDate } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const CHECK_DAYS = 30;
const STATUS: Record<OfferStatus, { label: string; tone: 'green' | 'gray' | 'amber' | 'red' | 'blue' }> = {
  live: { label: 'Live', tone: 'green' }, approved: { label: 'Ready', tone: 'blue' }, paused: { label: 'Paused', tone: 'gray' },
  submitted: { label: 'Waiting', tone: 'amber' }, rejected: { label: 'Rejected', tone: 'red' },
};
const LINK_OK = /^https:\/\/[a-z0-9.-]+\.[a-z]{2,}(\/[^\s"'<>]*)?$/;
const CODE_OK = /^[A-Za-z0-9._-]{2,40}$/;

const blank = (): OfferInput => ({
  id: null, brand_id: null, new_brand: '', new_brand_site: '', title: '', code: '', link: '', reward_type: 'percentage_discount',
  value: '', max: '', min: '', description: '', terms: '', steps: '', valid_until: '', category: 'shopping', audience: 'public',
});
const fromOffer = (o: Offer): OfferInput => ({
  id: o.id, brand_id: o.brand_id, new_brand: '', new_brand_site: '', title: o.title, code: o.code ?? '', link: o.link ?? '',
  reward_type: o.reward_type === 'manual' ? 'other' : o.reward_type, value: o.value?.toString() ?? '', max: o.max?.toString() ?? '',
  min: o.min?.toString() ?? '', description: o.description ?? '', terms: o.terms ?? '', steps: o.steps ?? '',
  valid_until: o.valid_until ? new Date(o.valid_until).toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' }) : '',
  category: o.category, audience: o.audience,
});
const checkFresh = (d: string | null) => !!d && (Date.now() - new Date(`${d}T00:00:00+05:30`).getTime()) / 864e5 <= CHECK_DAYS;
const expired = (o: Offer) => !!o.valid_until && new Date(o.valid_until).getTime() <= Date.now();

function problems(v: OfferInput): string[] {
  const p: string[] = [];
  if (!v.id && !v.brand_id && v.new_brand.trim().length < 2) p.push('Pick a brand, or type a new brand name.');
  if (v.new_brand_site && !LINK_OK.test(v.new_brand_site.trim())) p.push('The brand website must start with https://');
  if (v.title.trim().length < 3) p.push('Give the offer a title.');
  if (!v.code.trim() && !v.link.trim()) p.push('Give a code, a link, or both.');
  if (v.code.trim() && !CODE_OK.test(v.code.trim())) p.push('Codes can use letters, numbers, dots, dashes and underscores.');
  if (v.link.trim() && !LINK_OK.test(v.link.trim())) p.push('The link must start with https://');
  if (v.reward_type === 'percentage_discount' && !(Number(v.value) > 0 && Number(v.value) <= 100)) p.push('Give a percentage from 1 to 100.');
  return p;
}

export function BenefitxManagerOffers() {
  const [rows, setRows] = useState<Offer[]>([]);
  const [brands, setBrands] = useState<{ id: string; name: string }[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<'all' | OfferStatus>('all');
  const [edit, setEdit] = useState<OfferInput | null>(null);
  const [saving, setSaving] = useState(false);
  const [tried, setTried] = useState(false);

  const load = useCallback(async () => {
    try { const [o, b] = await Promise.all([fetchOffers(), fetchBrandChoices()]); setRows(o); setBrands(b); }
    catch (err) { setError((err as Error).message); } finally { setLoading(false); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const list = useMemo(() => rows.filter((o) => {
    if (filter !== 'all' && o.status !== filter) return false;
    const s = q.trim().toLowerCase();
    return !s || o.title.toLowerCase().includes(s) || (o.brand ?? '').toLowerCase().includes(s) || (o.code ?? '').toLowerCase().includes(s);
  }), [rows, q, filter]);
  const count = (s: OfferStatus) => rows.filter((o) => o.status === s).length;

  const act = async (done: string, work: () => Promise<unknown>) => {
    setError(''); setSuccess('');
    try { await work(); await load(); setSuccess(done); } catch (err) { setError((err as Error).message); }
  };

  const submit = async () => {
    if (!edit) return;
    setTried(true);
    if (problems(edit).length) return;
    setSaving(true); setError(''); setSuccess('');
    try {
      await saveOffer(edit);
      setSuccess(edit.id ? 'Offer saved. If you changed the code or link, check it again.' : 'Offer added. Test the code on the brand\'s site, mark it checked, then put it live.');
      setEdit(null); setTried(false); await load();
    } catch (err) { setError((err as Error).message); } finally { setSaving(false); }
  };

  const issues = edit ? problems(edit) : [];
  const type = edit ? REWARD_TYPES.find((t) => t.id === edit.reward_type) : null;
  const set = (patch: Partial<OfferInput>) => edit && setEdit({ ...edit, ...patch });

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Offers"
        subtitle={`Add a brand's coupon code or deal link. Test it on the brand's site, mark it checked, then put it live. A check lasts ${CHECK_DAYS} days.`}
        actions={<Button onClick={() => { setTried(false); setEdit(blank()); }}><Plus className="mr-1 h-4 w-4" />Add offer</Button>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-3 flex flex-wrap items-center gap-2">
        <div className="relative w-full max-w-xs">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
          <input className={`${inputClass} pl-9`} placeholder="Search brand, title or code" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Search offers" />
        </div>
        {([['all', `All ${rows.length}`], ['live', `Live ${count('live')}`], ['approved', `Ready ${count('approved')}`], ['paused', `Paused ${count('paused')}`]] as const).map(([f, l]) => (
          <button key={f} type="button" onClick={() => setFilter(f)} aria-pressed={filter === f}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold ${filter === f ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>{l}</button>
        ))}
      </div>

      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : list.length === 0 ? (
          <EmptyState title={rows.length ? 'No offers match' : 'No offers yet'} body={rows.length ? 'Try another search or filter.' : 'Add the first offer for a brand.'} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Offer</th><th className={thClass}>Code or link</th><th className={thClass}>Who sees it</th>
                <th className={thClass}>Status</th><th className={thClass}>Checked</th><th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {list.map((o) => {
                  const fresh = checkFresh(o.verified_on);
                  const canLive = o.status !== 'live' && o.status !== 'rejected' && o.status !== 'submitted' && fresh && !expired(o);
                  return (
                    <tr key={o.id}>
                      <td className={tdClass}>
                        <p className="text-xs font-semibold uppercase tracking-wide text-gray-500">{o.brand ?? 'No brand'}</p>
                        <p className="max-w-sm font-semibold text-gray-900">{o.title}</p>
                        <p className="text-xs text-gray-500">{o.category}{o.valid_until ? ` · ends ${formatDate(o.valid_until)}` : ''}{expired(o) ? ' · expired' : ''}</p>
                      </td>
                      <td className={tdClass}>
                        {o.coupon_type === 'unique' ? <Chip tone="teal">One code per person</Chip> : o.code ? <span className="font-mono text-sm">{o.code}</span> : <span className="text-xs text-gray-500">No code</span>}
                        {o.link && <a href={o.link} target="_blank" rel="noreferrer noopener" className="block max-w-[220px] truncate text-xs text-blue-700 hover:underline">{o.link}</a>}
                      </td>
                      <td className={tdClass}>{AUDIENCES.find((a) => a.id === o.audience)?.label ?? o.audience}</td>
                      <td className={tdClass}><Chip tone={STATUS[o.status].tone}>{STATUS[o.status].label}</Chip></td>
                      <td className={tdClass}>
                        {o.verified_on ? <span className={fresh ? '' : 'text-amber-700'}>{formatDate(o.verified_on)}{fresh ? '' : ' (old)'}</span> : <span className="text-amber-700">Not yet</span>}
                        {o.verified_by && <span className="block text-xs text-gray-500">{o.verified_by}</span>}
                      </td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab label={`Actions for ${o.title}`} items={[
                          { label: 'Edit', onSelect: () => { setTried(false); setEdit(fromOffer(o)); } },
                          { label: 'I tested it today', onSelect: () => act('Marked as checked today.', () => setOffer(o.id, 'checked')) },
                          o.status === 'live'
                            ? { label: 'Pause', onSelect: () => act('Paused. It is off the site.', () => setOffer(o.id, 'pause')) }
                            : { label: 'Put live', disabled: !canLive, hint: !fresh ? `Mark it tested first (within ${CHECK_DAYS} days)` : expired(o) ? 'The end date has passed' : o.status === 'submitted' ? 'Waiting for an admin' : undefined,
                                onSelect: () => act('Live on BenefitX.', () => setOffer(o.id, 'live')) },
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

      {edit && (
        <Modal wide title={edit.id ? 'Edit offer' : 'Add an offer'} onClose={() => setEdit(null)} footer={<>
          <Button variant="secondary" onClick={() => setEdit(null)}>Cancel</Button>
          <Button onClick={submit} isLoading={saving}>{edit.id ? 'Save' : 'Add offer'}</Button>
        </>}>
          <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
            {!edit.id && (
              <div className="md:col-span-2">
                <label className={labelClass} htmlFor="o-brand">Brand</label>
                <select id="o-brand" className={inputClass} value={edit.brand_id ?? ''} onChange={(e) => set({ brand_id: e.target.value || null })}>
                  <option value="">A new brand…</option>
                  {brands.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                </select>
                {!edit.brand_id && (
                  <div className="mt-2 grid grid-cols-1 gap-2 md:grid-cols-2">
                    <input className={inputClass} placeholder="New brand name" value={edit.new_brand} onChange={(e) => set({ new_brand: e.target.value })} aria-label="New brand name" />
                    <input className={inputClass} placeholder="https://brand.com" value={edit.new_brand_site} onChange={(e) => set({ new_brand_site: e.target.value })} aria-label="New brand website" />
                  </div>
                )}
              </div>
            )}
            <div className="md:col-span-2">
              <label className={labelClass} htmlFor="o-title">Title, as shoppers see it</label>
              <input id="o-title" className={inputClass} maxLength={140} placeholder="Flat 15% off sitewide" value={edit.title} onChange={(e) => set({ title: e.target.value })} />
            </div>
            <div>
              <label className={labelClass} htmlFor="o-code">Coupon code</label>
              <input id="o-code" className={`${inputClass} font-mono`} maxLength={40} placeholder="SAVE15" value={edit.code} onChange={(e) => set({ code: e.target.value.toUpperCase() })} />
            </div>
            <div>
              <label className={labelClass} htmlFor="o-link">Link to the brand's page</label>
              <input id="o-link" className={inputClass} placeholder="https://brand.com/sale" value={edit.link} onChange={(e) => set({ link: e.target.value })} />
            </div>
            <div>
              <label className={labelClass} htmlFor="o-type">Kind of offer</label>
              <select id="o-type" className={inputClass} value={edit.reward_type} onChange={(e) => set({ reward_type: e.target.value as OfferInput['reward_type'] })}>
                {REWARD_TYPES.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
              </select>
            </div>
            {type?.value && (
              <div>
                <label className={labelClass} htmlFor="o-value">{type.value}</label>
                <input id="o-value" type="number" min={0} className={inputClass} value={edit.value} onChange={(e) => set({ value: e.target.value })} />
              </div>
            )}
            <div>
              <label className={labelClass} htmlFor="o-max">Most it takes off (₹, optional)</label>
              <input id="o-max" type="number" min={0} className={inputClass} value={edit.max} onChange={(e) => set({ max: e.target.value })} />
            </div>
            <div>
              <label className={labelClass} htmlFor="o-min">Minimum order (₹, optional)</label>
              <input id="o-min" type="number" min={0} className={inputClass} value={edit.min} onChange={(e) => set({ min: e.target.value })} />
            </div>
            <div>
              <label className={labelClass} htmlFor="o-cat">Category</label>
              <select id="o-cat" className={inputClass} value={edit.category} onChange={(e) => set({ category: e.target.value as OfferInput['category'] })}>
                {CATEGORIES.map((c) => <option key={c} value={c}>{c[0].toUpperCase() + c.slice(1)}</option>)}
              </select>
            </div>
            <div>
              <label className={labelClass} htmlFor="o-until">Ends on (optional)</label>
              <input id="o-until" type="date" className={inputClass} value={edit.valid_until} onChange={(e) => set({ valid_until: e.target.value })} />
            </div>
            <fieldset className="md:col-span-2">
              <legend className={labelClass}>Who sees it</legend>
              <div className="grid grid-cols-1 gap-2 md:grid-cols-3">
                {AUDIENCES.map((a) => (
                  <label key={a.id} className={`flex cursor-pointer gap-2 rounded-lg border p-3 text-sm ${edit.audience === a.id ? 'border-blue-500 bg-blue-50' : 'border-gray-200'}`}>
                    <input type="radio" name="o-aud" className="mt-0.5" checked={edit.audience === a.id} onChange={() => set({ audience: a.id })} />
                    <span><span className="font-semibold text-gray-900">{a.label}</span><span className="block text-xs text-gray-500">{a.hint}</span></span>
                  </label>
                ))}
              </div>
            </fieldset>
            <div className="md:col-span-2">
              <label className={labelClass} htmlFor="o-desc">Short description</label>
              <textarea id="o-desc" rows={2} maxLength={600} className={inputClass} value={edit.description} onChange={(e) => set({ description: e.target.value })} />
            </div>
            <div className="md:col-span-2">
              <label className={labelClass} htmlFor="o-terms">Terms and conditions</label>
              <textarea id="o-terms" rows={3} maxLength={2000} className={inputClass} placeholder="Valid once per customer. Not valid on sale items." value={edit.terms} onChange={(e) => set({ terms: e.target.value })} />
            </div>
            <div className="md:col-span-2">
              <label className={labelClass} htmlFor="o-steps">How to use it (optional)</label>
              <textarea id="o-steps" rows={2} maxLength={1000} className={inputClass} placeholder="Add items to the cart and enter the code at checkout." value={edit.steps} onChange={(e) => set({ steps: e.target.value })} />
            </div>
          </div>
          {tried && issues.length > 0 && (
            <ul className="mt-4 list-disc space-y-1 rounded-lg bg-red-50 p-3 pl-8 text-sm text-red-700">{issues.map((i) => <li key={i}>{i}</li>)}</ul>
          )}
          <p className="mt-4 text-xs text-gray-500">Only add offers the brand really runs. New offers start as Ready, not live.</p>
        </Modal>
      )}
    </BenefitxLayout>
  );
}
