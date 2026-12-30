import { useCallback, useEffect, useMemo, useState } from 'react';
import { Plus, Upload } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import {
  CATEGORIES, CATEGORY_LABEL, CHECK_WINDOW_DAYS, DISCOUNT_LABEL, PAYMENT_LABEL, formatDate, isCheckFresh, todayIST,
  type Category, type DiscountKind, type PaymentType,
} from './benefitxApi';
import {
  AGENT_LABEL, CSV_COLUMNS, NETWORK_LABEL, SOURCE_LABEL,
  deleteCardOffer, deleteSource, fetchCardOfferHistory, fetchCardOffers, fetchCards, fetchSources, importCardOffers, markCardOfferChecked, parseCsv,
  saveCardOffer, saveSource, setCardOfferStatus,
  type AgentCheck, type CardOfferInput, type CardOfferRow, type CardRow, type Network, type Reading, type SourceKind, type SourceRow,
} from './cardsApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const rs = (n: number) => `₹${Number(n).toLocaleString('en-IN')}`;
const benefit = (b: CardOfferRow) =>
  b.discount_kind === 'percent' ? `${Number(b.discount_value)}% instant`
  : b.discount_kind === 'flat' ? `${rs(b.discount_value)} instant`
  : b.discount_kind === 'cashback_percent' ? `${Number(b.discount_value)}% cashback` : `${rs(b.discount_value)} cashback`;
const READING: Record<Reading, [string, 'green' | 'red' | 'amber']> = { allowed: ['Agent may read', 'green'], not_allowed: ['Agent may not read', 'red'], unreviewed: ['Terms not reviewed', 'amber'] };
const hostOf = (url: string) => (/^https:\/\/([^/:?#@\s]+)/i.exec(url)?.[1] || '').toLowerCase();
const CARD_PAYMENTS: PaymentType[] = ['credit_card', 'debit_card', 'credit_emi', 'debit_emi'];

type Filter = 'card' | 'review' | 'drafts' | 'all';
const FILTERS: [Filter, string][] = [['card', 'Card and network offers'], ['review', 'Needs a person'], ['drafts', 'Drafts'], ['all', 'All bank offers']];

/** Card offers: bank offers linked to cards or a network, the agent's last check, CSV import and which sites the agent may read. */
export function BenefitxCardOffers() {
  const [offers, setOffers] = useState<CardOfferRow[]>([]);
  const [cards, setCards] = useState<CardRow[]>([]);
  const [sources, setSources] = useState<{ sources: SourceRow[]; unreviewed: string[] }>({ sources: [], unreviewed: [] });
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [filter, setFilter] = useState<Filter>('card');
  const [edit, setEdit] = useState<CardOfferRow | 'new' | null>(null);
  const [importing, setImporting] = useState(false);
  const [editSource, setEditSource] = useState<SourceRow | string | null>(null);
  const [history, setHistory] = useState<CardOfferRow | null>(null);
  const today = todayIST();

  const load = useCallback(async () => {
    try {
      const [o, c, s] = await Promise.all([fetchCardOffers(), fetchCards(), fetchSources()]);
      setOffers(o); setCards(c); setSources(s);
    } catch (err) { setError((err as Error).message); } finally { setLoading(false); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<unknown>) => {
    setError(''); setSuccess('');
    try { await work(); await load(); setSuccess(done); } catch (err) { setError((err as Error).message); }
  };
  const cardById = useMemo(() => new Map(cards.map((c) => [c.id, c])), [cards]);
  const needsPerson = (o: CardOfferRow) => o.status === 'live' && (['needs_review', 'unreadable', 'not_allowed'].includes(o.agent?.outcome || '') || !isCheckFresh(o.verified_on));
  const isCardOffer = (o: CardOfferRow) => o.card_ids.length > 0 || !!o.network || CARD_PAYMENTS.includes(o.payment_type);
  const shown = offers.filter((o) => filter === 'all' || (filter === 'card' && isCardOffer(o)) || (filter === 'review' && needsPerson(o)) || (filter === 'drafts' && o.status === 'draft'));
  const live = offers.filter((o) => o.status === 'live' && isCardOffer(o));

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Card offers"
        subtitle="Bank offers tied to particular cards or a card network. Shown on the site only while live, unexpired and checked in the last 30 days. The agent re-checks offers on sites you allow below."
        actions={<div className="flex gap-2">
          <Button size="sm" variant="secondary" onClick={() => setImporting(true)}><Upload className="w-4 h-4 mr-1.5" />Import CSV</Button>
          <Button size="sm" onClick={() => setEdit('new')}><Plus className="w-4 h-4 mr-1.5" />Add card offer</Button>
        </div>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-4 grid grid-cols-2 gap-3 md:grid-cols-4">
        {[
          ['Card offers live', String(live.length), `${cards.filter((c) => c.is_live).length} cards shown`],
          ['Needs a person', String(offers.filter(needsPerson).length), 'Changes found, unreadable, or check too old'],
          ['Taken down by the agent', String(offers.filter((o) => ['taken_down', 'expired'].includes(o.agent?.outcome || '')).length), 'Ended or no longer listed'],
          ['Sites not reviewed', String(sources.unreviewed.length), 'Their offers are checked by hand only'],
        ].map(([k, v, h]) => (
          <Card key={k}><p className="text-xs text-gray-500">{k}</p><p className="mt-1 text-xl font-bold text-gray-900">{v}</p><p className="mt-0.5 text-xs text-gray-500">{h}</p></Card>
        ))}
      </div>

      <div className="mb-3 flex flex-wrap gap-2" role="group" aria-label="Show">
        {FILTERS.map(([k, label]) => (
          <button key={k} type="button" onClick={() => setFilter(k)} aria-pressed={filter === k}
            className={`rounded-full px-3 py-1 text-xs font-medium ${filter === k ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>{label}</button>
        ))}
      </div>

      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : shown.length === 0 ? (
          <EmptyState title="Nothing here" body="Add a card offer from the bank's, network's or brand's own page, or import a CSV. Imported rows arrive as drafts for a person to check."
            action={<Button size="sm" onClick={() => setEdit('new')}><Plus className="w-4 h-4 mr-1.5" />Add card offer</Button>} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Offer</th><th className={thClass}>Benefit</th><th className={thClass}>Valid</th><th className={thClass}>Checked</th><th className={thClass}>Status</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {shown.map((o) => {
                  const fresh = isCheckFresh(o.verified_on);
                  const ended = !!o.valid_until && o.valid_until < today;
                  const ag = o.agent?.outcome ? AGENT_LABEL[o.agent.outcome] : null;
                  const linked = o.card_ids.map((id) => cardById.get(id)).filter(Boolean) as CardRow[];
                  return (
                    <tr key={o.id}>
                      <td className={tdClass}>
                        <p className="font-semibold text-gray-900">{o.bank} · {o.brand_name}</p>
                        <p className="max-w-xs whitespace-normal text-xs text-gray-600">{o.title}</p>
                        <div className="mt-1 flex max-w-sm flex-wrap gap-1">
                          {linked.map((c) => <Chip key={c.id} tone="blue">{c.card_name}{c.variant ? ` ${c.variant}` : ''}</Chip>)}
                          {o.network && <Chip tone="teal">{NETWORK_LABEL[o.network]} network</Chip>}
                          {!linked.length && !o.network && <Chip>{PAYMENT_LABEL[o.payment_type]}{o.card_name ? ` · ${o.card_name}` : ''}</Chip>}
                          <Chip title={o.source_url}>{SOURCE_LABEL[o.source_kind]}</Chip>
                          <Chip tone={READING[o.source_reading][1]} title={hostOf(o.source_url)}>{READING[o.source_reading][0]}</Chip>
                        </div>
                      </td>
                      <td className={tdClass}>
                        <p>{benefit(o)}</p>
                        <p className="text-xs text-gray-500">{o.max_discount ? `up to ${rs(o.max_discount)}` : 'no cap given'}{o.min_spend ? ` · min ${rs(o.min_spend)}` : ''}</p>
                      </td>
                      <td className={tdClass}>
                        <p>{o.valid_from ? formatDate(o.valid_from) : 'Now'} – {o.valid_until ? formatDate(o.valid_until) : 'no end'}</p>
                        {ended && <Chip tone="red">Ended</Chip>}
                      </td>
                      <td className={tdClass}>
                        {o.verified_on ? <><p className={fresh ? '' : 'text-amber-700'}>{formatDate(o.verified_on)}</p><p className="text-xs text-gray-500">by {(o.verified_by || 'team').split('@')[0]}</p></> : <Chip tone="amber">Not checked</Chip>}
                        {o.verified_on && !fresh && <Chip tone="amber">Older than {CHECK_WINDOW_DAYS} days: hidden</Chip>}
                        {ag && <div className="mt-1"><Chip tone={ag[1]} title={o.agent?.note || undefined}>{ag[0]}</Chip></div>}
                        {o.agent?.outcome === 'needs_review' && o.agent.proposal && <p className="mt-1 max-w-[14rem] text-[11px] text-amber-800">Page says: {Object.entries(o.agent.proposal).map(([k, v]) => `${k.replace(/_/g, ' ')} ${String(v)}`).join(', ')}</p>}
                      </td>
                      <td className={tdClass}><Chip tone={o.status === 'live' ? (fresh && !ended ? 'green' : 'amber') : 'gray'}>{o.status === 'live' ? (fresh && !ended ? 'Live' : 'Live, hidden') : o.status === 'draft' ? 'Draft' : 'Paused'}</Chip></td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab label={`Actions for ${o.title}`} items={[
                          { label: 'Edit…', onSelect: () => setEdit(o) },
                          { label: 'Open the source page', onSelect: () => window.open(o.source_url, '_blank', 'noopener,noreferrer') },
                          { label: 'Mark checked today', hint: 'Only after reading the source page yourself', onSelect: () => run(`${o.title} marked as checked today.`, () => markCardOfferChecked(o.id)) },
                          o.status === 'live'
                            ? { label: 'Pause', onSelect: () => run(`${o.title} paused.`, () => setCardOfferStatus(o.id, 'paused')) }
                            : { label: 'Make live', disabled: !fresh || ended, hint: ended ? 'It has ended' : !fresh ? 'Check it on the source page first' : undefined, onSelect: () => run(`${o.title} is live.`, () => setCardOfferStatus(o.id, 'live')) },
                          { label: 'Agent checks…', onSelect: () => setHistory(o) },
                          { label: 'Review the site…', onSelect: () => setEditSource(sources.sources.find((s) => s.host === hostOf(o.source_url)) || hostOf(o.source_url)) },
                          { label: 'Delete', danger: true, onSelect: () => { if (window.confirm(`Delete "${o.title}"? This cannot be undone.`)) run('Offer deleted.', () => deleteCardOffer(o.id)); } },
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

      <h2 className="mb-1 mt-8 text-sm font-bold text-gray-900">Sources the agent may read</h2>
      <p className="mb-2 text-xs text-gray-600">The agent opens a source page only when its site is marked “may read” here after a person has read the site&apos;s terms of use, and only when the site&apos;s robots.txt allows it. Other offers must be checked by hand.</p>
      <Card padding="none">
        {loading ? null : sources.sources.length + sources.unreviewed.length === 0 ? (
          <EmptyState title="No sites yet" body="Sites appear here once an offer links to them." />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Site</th><th className={thClass}>Automated reading</th><th className={thClass}>Terms reviewed</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {sources.sources.map((s) => (
                  <tr key={s.host}>
                    <td className={tdClass}><p className="font-semibold text-gray-900">{s.name || s.host}</p><p className="text-xs text-gray-500">{s.host}</p>{s.note && <p className="max-w-sm whitespace-normal text-xs text-gray-600">{s.note}</p>}</td>
                    <td className={tdClass}><Chip tone={READING[s.automated_reading][1]}>{READING[s.automated_reading][0]}</Chip></td>
                    <td className={tdClass}>{s.reviewed_on ? <><p>{formatDate(s.reviewed_on)}</p><p className="text-xs text-gray-500">by {(s.reviewed_by || 'team').split('@')[0]}</p></> : <Chip tone="amber">Not reviewed</Chip>}</td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${s.host}`} items={[
                        { label: 'Review…', onSelect: () => setEditSource(s) },
                        { label: 'Open its terms', disabled: !s.terms_url, hint: 'No terms page added', onSelect: () => window.open(s.terms_url!, '_blank', 'noopener,noreferrer') },
                        { label: `Open ${s.host}/robots.txt`, onSelect: () => window.open(`https://${s.host}/robots.txt`, '_blank', 'noopener,noreferrer') },
                        { label: 'Remove', danger: true, onSelect: () => { if (window.confirm(`Remove ${s.host}? The agent will stop reading it.`)) run(`${s.host} removed.`, () => deleteSource(s.host)); } },
                      ]} />
                    </td>
                  </tr>
                ))}
                {sources.unreviewed.map((h) => (
                  <tr key={h}>
                    <td className={tdClass}><p className="font-semibold text-gray-900">{h}</p></td>
                    <td className={tdClass}><Chip tone="amber">Terms not reviewed</Chip></td>
                    <td className={tdClass}><Chip tone="amber">Not reviewed</Chip></td>
                    <td className={`${tdClass} text-right`}><Kebab label={`Actions for ${h}`} items={[{ label: 'Review…', onSelect: () => setEditSource(h) }]} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {edit && <OfferModal offer={edit === 'new' ? null : edit} cards={cards} onClose={() => setEdit(null)} onSaved={async (t) => { setEdit(null); await load(); setSuccess(`${t} saved.`); }} />}
      {importing && <ImportModal onClose={() => setImporting(false)} onDone={async (m) => { setImporting(false); await load(); setSuccess(m); }} />}
      {editSource && <SourceModal source={typeof editSource === 'string' ? null : editSource} host={typeof editSource === 'string' ? editSource : editSource.host}
        onClose={() => setEditSource(null)} onSaved={async (h) => { setEditSource(null); await load(); setSuccess(`${h} saved.`); }} />}
      {history && <HistoryModal offer={history} onClose={() => setHistory(null)} />}
    </BenefitxLayout>
  );
}

const BLANK: CardOfferInput = {
  bank: '', payment_type: 'credit_card', card_name: null, network: null, source_kind: 'bank_page', brand_name: '', category: 'shopping', title: '',
  discount_kind: 'percent', discount_value: 10, max_discount: null, min_spend: null, valid_from: null, valid_until: null, how_to: null, terms: null, source_url: '',
};

function OfferModal({ offer, cards, onClose, onSaved }: { offer: CardOfferRow | null; cards: CardRow[]; onClose: () => void; onSaved: (t: string) => void }) {
  const [f, setF] = useState<CardOfferInput>(() => {
    if (!offer) return BLANK;
    const { id: _i, status: _s, verified_on: _v, verified_by: _b, updated_at: _u, card_ids: _c, source_reading: _r, agent: _a, ...rest } = offer;
    void _i; void _s; void _v; void _b; void _u; void _c; void _r; void _a;
    return rest;
  });
  const [picked, setPicked] = useState<string[]>(offer?.card_ids || []);
  const [cq, setCq] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const set = <K extends keyof CardOfferInput>(k: K, v: CardOfferInput[K]) => setF((x) => ({ ...x, [k]: v }));
  const num = (v: string) => (v.trim() === '' ? null : Number(v));
  const pct = f.discount_kind === 'percent' || f.discount_kind === 'cashback_percent';
  const urlOk = /^https:\/\/[^\s/]+\.[^\s]+$/.test(f.source_url.trim());
  const valid = f.bank.trim().length >= 2 && f.brand_name.trim().length >= 2 && f.title.trim().length >= 5 && urlOk
    && f.discount_value > 0 && (!pct || f.discount_value <= 100) && (!f.valid_from || !f.valid_until || f.valid_until >= f.valid_from);
  const choices = cards.filter((c) => picked.includes(c.id) || !cq.trim() || `${c.issuer} ${c.card_name} ${c.variant || ''}`.toLowerCase().includes(cq.trim().toLowerCase()));
  const save = async () => {
    setSaving(true); setError('');
    try {
      await saveCardOffer(offer?.id || null, {
        ...f, bank: f.bank.trim(), brand_name: f.brand_name.trim(), title: f.title.trim(), source_url: f.source_url.trim(),
        card_name: f.card_name?.trim() || null, how_to: f.how_to?.trim() || null, terms: f.terms?.trim() || null,
      }, picked);
      onSaved(f.title.trim());
    } catch (e) { setError((e as Error).message); setSaving(false); }
  };
  return (
    <Modal title={offer ? 'Edit card offer' : 'Add card offer'} onClose={onClose} wide footer={<><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} isLoading={saving} disabled={!valid}>Save</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="mb-3 text-xs text-gray-600">Copy only what the source page says; never guess a number or a date. A new offer is saved as a draft. Read it on the source page, then use “Mark checked today” and “Make live”.</p>
      <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
        <div><label className={labelClass} htmlFor="bx-co-bank">Bank (or network)</label><input id="bx-co-bank" className={inputClass} maxLength={60} value={f.bank} onChange={(e) => set('bank', e.target.value)} autoFocus /></div>
        <div><label className={labelClass} htmlFor="bx-co-brand">Brand</label><input id="bx-co-brand" className={inputClass} maxLength={80} value={f.brand_name} onChange={(e) => set('brand_name', e.target.value)} /></div>
        <div><label className={labelClass} htmlFor="bx-co-pay">Paid with</label>
          <select id="bx-co-pay" className={inputClass} value={f.payment_type} onChange={(e) => set('payment_type', e.target.value as PaymentType)}>{(Object.keys(PAYMENT_LABEL) as PaymentType[]).map((k) => <option key={k} value={k}>{PAYMENT_LABEL[k]}</option>)}</select></div>
        <div><label className={labelClass} htmlFor="bx-co-net">Whole card network (optional)</label>
          <select id="bx-co-net" className={inputClass} value={f.network || ''} onChange={(e) => set('network', (e.target.value || null) as Network | null)}>
            <option value="">No, specific cards or the bank&apos;s cards</option>{(Object.keys(NETWORK_LABEL) as Network[]).map((n) => <option key={n} value={n}>{NETWORK_LABEL[n]} cards</option>)}</select></div>
        <div className="md:col-span-2">
          <p className={labelClass}>Cards it applies to (leave empty for all of the bank&apos;s cards of that type)</p>
          <input className={`${inputClass} mb-2`} placeholder="Search cards" value={cq} onChange={(e) => setCq(e.target.value)} aria-label="Search cards" />
          {cards.length === 0 ? <p className="text-xs text-gray-500">No cards yet. Add them under Cards.</p> : (
            <div className="flex max-h-32 flex-wrap gap-1.5 overflow-y-auto">
              {choices.map((c) => {
                const on = picked.includes(c.id);
                return <button key={c.id} type="button" aria-pressed={on} onClick={() => setPicked((p) => (on ? p.filter((x) => x !== c.id) : [...p, c.id]))}
                  className={`rounded-full px-2.5 py-1 text-xs font-medium ${on ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
                  {c.issuer} · {c.card_name}{c.variant ? ` ${c.variant}` : ''}</button>;
              })}
            </div>
          )}
        </div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-co-title">Title</label><input id="bx-co-title" className={inputClass} maxLength={140} value={f.title} onChange={(e) => set('title', e.target.value)} placeholder="10% instant discount with … credit cards" /></div>
        <div><label className={labelClass} htmlFor="bx-co-kind">Benefit</label>
          <div className="flex gap-2">
            <input type="number" min={0} step="0.01" className={`${inputClass} w-28`} value={f.discount_value} onChange={(e) => set('discount_value', Number(e.target.value))} aria-label="Amount" />
            <select id="bx-co-kind" className={inputClass} value={f.discount_kind} onChange={(e) => set('discount_kind', e.target.value as DiscountKind)}>{(Object.keys(DISCOUNT_LABEL) as DiscountKind[]).map((k) => <option key={k} value={k}>{DISCOUNT_LABEL[k]}</option>)}</select>
          </div></div>
        <div><label className={labelClass} htmlFor="bx-co-cat">Category</label>
          <select id="bx-co-cat" className={inputClass} value={f.category} onChange={(e) => set('category', e.target.value as Category)}>{CATEGORIES.map((c) => <option key={c} value={c}>{CATEGORY_LABEL[c]}</option>)}</select></div>
        <div><label className={labelClass} htmlFor="bx-co-max">Maximum discount, ₹ (optional)</label><input id="bx-co-max" type="number" min={1} className={inputClass} value={f.max_discount ?? ''} onChange={(e) => set('max_discount', num(e.target.value))} /></div>
        <div><label className={labelClass} htmlFor="bx-co-min">Minimum spend, ₹ (optional)</label><input id="bx-co-min" type="number" min={0} className={inputClass} value={f.min_spend ?? ''} onChange={(e) => set('min_spend', num(e.target.value))} /></div>
        <div><label className={labelClass} htmlFor="bx-co-from">Valid from (optional)</label><input id="bx-co-from" type="date" className={inputClass} value={f.valid_from || ''} onChange={(e) => set('valid_from', e.target.value || null)} /></div>
        <div><label className={labelClass} htmlFor="bx-co-until">Valid till (optional)</label><input id="bx-co-until" type="date" className={inputClass} value={f.valid_until || ''} onChange={(e) => set('valid_until', e.target.value || null)} /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-co-url">Source page</label><input id="bx-co-url" className={inputClass} maxLength={500} value={f.source_url} onChange={(e) => set('source_url', e.target.value)} placeholder="https://…" />
          {f.source_url && !urlOk && <p className="mt-1 text-xs text-red-600">Use the full https:// address.</p>}</div>
        <div><label className={labelClass} htmlFor="bx-co-src">Where it came from</label>
          <select id="bx-co-src" className={inputClass} value={f.source_kind} onChange={(e) => set('source_kind', e.target.value as SourceKind)}>{(Object.keys(SOURCE_LABEL) as SourceKind[]).map((k) => <option key={k} value={k}>{SOURCE_LABEL[k]}</option>)}</select></div>
        <div><label className={labelClass} htmlFor="bx-co-cn">Card wording on the page (optional)</label><input id="bx-co-cn" className={inputClass} maxLength={80} value={f.card_name || ''} onChange={(e) => set('card_name', e.target.value)} placeholder="e.g. Platinum and Signature cards" /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-co-how">How to get it (optional)</label><textarea id="bx-co-how" rows={2} className={inputClass} maxLength={1000} value={f.how_to || ''} onChange={(e) => set('how_to', e.target.value)} /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-co-terms">Terms (optional)</label><textarea id="bx-co-terms" rows={3} className={inputClass} maxLength={4000} value={f.terms || ''} onChange={(e) => set('terms', e.target.value)} /></div>
      </div>
    </Modal>
  );
}

function ImportModal({ onClose, onDone }: { onClose: () => void; onDone: (message: string) => void }) {
  const [rows, setRows] = useState<Record<string, string>[]>([]);
  const [unknown, setUnknown] = useState<string[]>([]);
  const [result, setResult] = useState<{ created: number; errors: { row: number; error: string }[] } | null>(null);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const read = async (file: File | undefined) => {
    setError(''); setResult(null); setRows([]);
    if (!file) return;
    if (file.size > 1_000_000) { setError('Use a file under 1 MB (about 500 rows).'); return; }
    const p = parseCsv(await file.text());
    if (p.rows.length > 500) { setError(`The file has ${p.rows.length} rows; import at most 500 at a time.`); return; }
    setRows(p.rows); setUnknown(p.unknown);
  };
  const go = async () => {
    setSaving(true); setError('');
    try {
      const r = await importCardOffers(rows);
      if (r.errors.length) { setResult(r); setSaving(false); }
      else onDone(`${r.created} offer${r.created === 1 ? '' : 's'} imported as drafts. Check each on its source page before making it live.`);
    } catch (e) { setError((e as Error).message); setSaving(false); }
  };
  return (
    <Modal title="Import card offers from CSV" onClose={result ? () => onDone(`${result.created} imported as drafts; ${result.errors.length} skipped.`) : onClose} wide
      footer={result ? <Button size="sm" onClick={() => onDone(`${result.created} imported as drafts; ${result.errors.length} skipped.`)}>Done</Button>
        : <><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={go} isLoading={saving} disabled={!rows.length}>Import {rows.length || ''} as drafts</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="text-xs text-gray-600">First row: column names. Columns: <code className="text-[11px]">{CSV_COLUMNS.join(', ')}</code>. <b>cards</b> holds card page addresses separated by “;” (from the Cards list). Every row arrives as a draft with no check date, whatever the file says.</p>
      <input type="file" accept=".csv,text/csv" className="mt-3 text-sm" onChange={(e) => read(e.target.files?.[0])} aria-label="CSV file" />
      {unknown.length > 0 && <p className="mt-2 text-xs text-amber-700">Ignored columns: {unknown.join(', ')}</p>}
      {rows.length > 0 && !result && (
        <div className="mt-3 max-h-56 overflow-auto rounded border border-gray-200">
          <table className="min-w-full text-xs"><thead className="bg-gray-50"><tr><th className="px-2 py-1 text-left">#</th><th className="px-2 py-1 text-left">Bank</th><th className="px-2 py-1 text-left">Brand</th><th className="px-2 py-1 text-left">Title</th><th className="px-2 py-1 text-left">Cards</th></tr></thead>
            <tbody>{rows.slice(0, 50).map((r, i) => <tr key={i} className="border-t border-gray-100"><td className="px-2 py-1">{i + 1}</td><td className="px-2 py-1">{r.bank}</td><td className="px-2 py-1">{r.brand_name}</td><td className="px-2 py-1">{r.title}</td><td className="px-2 py-1">{r.cards}</td></tr>)}</tbody>
          </table>
        </div>
      )}
      {result && (
        <div className="mt-3">
          <Notice kind="success">{result.created} imported as drafts.</Notice>
          <p className="mb-1 text-sm font-semibold text-gray-900">{result.errors.length} row{result.errors.length === 1 ? '' : 's'} skipped</p>
          <ul className="max-h-48 overflow-auto text-xs text-red-700">{result.errors.map((e) => <li key={e.row}>Row {e.row}: {e.error}</li>)}</ul>
        </div>
      )}
    </Modal>
  );
}

function SourceModal({ source, host, onClose, onSaved }: { source: SourceRow | null; host: string; onClose: () => void; onSaved: (host: string) => void }) {
  const [name, setName] = useState(source?.name || '');
  const [terms, setTerms] = useState(source?.terms_url || '');
  const [reading, setReading] = useState<Reading>(source?.automated_reading || 'unreviewed');
  const [note, setNote] = useState(source?.note || '');
  const [readNow, setReadNow] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const termsOk = !terms || /^https:\/\/[^\s/]+\.[^\s]+$/.test(terms.trim());
  const reviewed = readNow ? todayIST() : source?.reviewed_on || null;
  const valid = termsOk && (reading !== 'allowed' || (!!terms.trim() && !!reviewed));
  const save = async () => {
    setSaving(true); setError('');
    try {
      await saveSource({ host, name: name.trim() || null, terms_url: terms.trim() || null, automated_reading: reading, note: note.trim() || null, reviewed_on: reading === 'unreviewed' && !readNow ? null : reviewed });
      onSaved(host);
    } catch (e) { setError((e as Error).message); setSaving(false); }
  };
  return (
    <Modal title={`Review ${host}`} onClose={onClose} footer={<><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} isLoading={saving} disabled={!valid}>Save</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="mb-3 text-xs text-gray-600">Read the site&apos;s terms of use. Allow automated reading only if they do not forbid it (no ban on robots, scraping or copying for this use). If unsure, choose “may not read”: its offers are then checked by hand. The agent also obeys the site&apos;s <a className="text-blue-600 underline" href={`https://${host}/robots.txt`} target="_blank" rel="noopener noreferrer">robots.txt</a>.</p>
      <div className="space-y-4">
        <div><label className={labelClass} htmlFor="bx-s-name">Name (optional)</label><input id="bx-s-name" className={inputClass} maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="e.g. Bank offers page" /></div>
        <div><label className={labelClass} htmlFor="bx-s-terms">Terms of use page</label><input id="bx-s-terms" className={inputClass} maxLength={500} value={terms} onChange={(e) => setTerms(e.target.value)} placeholder="https://…" />
          {!termsOk && <p className="mt-1 text-xs text-red-600">Use the full https:// address.</p>}</div>
        <div><label className={labelClass} htmlFor="bx-s-read">Automated reading</label>
          <select id="bx-s-read" className={inputClass} value={reading} onChange={(e) => setReading(e.target.value as Reading)}>
            <option value="unreviewed">Not reviewed yet</option><option value="allowed">The agent may read it</option><option value="not_allowed">The agent may not read it</option>
          </select></div>
        <div><label className={labelClass} htmlFor="bx-s-note">What the terms say (optional)</label><textarea id="bx-s-note" rows={3} className={inputClass} maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Personal, non-commercial use only; no clause on robots." /></div>
        <label className="flex items-center gap-2 text-sm text-gray-700"><input type="checkbox" checked={readNow} onChange={(e) => setReadNow(e.target.checked)} />I read the terms today</label>
        {reading === 'allowed' && !reviewed && <p className="text-xs text-amber-700">Tick “I read the terms today” to allow automated reading.</p>}
      </div>
    </Modal>
  );
}

function HistoryModal({ offer, onClose }: { offer: CardOfferRow; onClose: () => void }) {
  const [rows, setRows] = useState<AgentCheck[] | null>(null);
  const [error, setError] = useState('');
  useEffect(() => { fetchCardOfferHistory(offer.id).then(setRows, (e: Error) => setError(e.message)); }, [offer.id]);
  return (
    <Modal title="Agent checks" onClose={onClose} wide footer={<Button size="sm" onClick={onClose}>Close</Button>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="mb-3 text-sm text-gray-700">{offer.title}</p>
      {!rows ? <p className="text-sm text-gray-500">Loading…</p> : rows.length === 0 ? <p className="text-sm text-gray-500">The agent has not checked this offer yet.</p> : (
        <ul className="divide-y divide-gray-100">
          {rows.map((r, i) => {
            const label = AGENT_LABEL[r.outcome as keyof typeof AGENT_LABEL];
            return (
              <li key={i} className="py-2 text-sm">
                <div className="flex flex-wrap items-center gap-2"><span className="text-xs text-gray-500">{new Date(r.ran_at).toLocaleString('en-IN')}</span><Chip tone={label?.[1] || 'gray'}>{label?.[0] || r.outcome}</Chip></div>
                {r.note && <p className="mt-1 text-gray-700">{r.note}</p>}
                {r.changes && <p className="mt-1 text-xs text-amber-800">Page: {Object.entries(r.changes.to).map(([k, v]) => `${k.replace(/_/g, ' ')} ${String(v)} (we have ${String(r.changes!.from[k] ?? '—')})`).join('; ')}</p>}
              </li>
            );
          })}
        </ul>
      )}
    </Modal>
  );
}
