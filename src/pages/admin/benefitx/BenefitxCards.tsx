import { useCallback, useEffect, useMemo, useState } from 'react';
import { Plus } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { slugify } from './benefitxApi';
import { KIND_LABEL, NETWORK_LABEL, deleteCard, fetchCards, saveCard, setCardLive, type CardInput, type CardKind, type CardRow, type Network } from './cardsApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

/** Cards: one row per card product (issuer, network, name, variant). Offers are linked to cards under Card offers. */
export function BenefitxCards() {
  const [cards, setCards] = useState<CardRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [edit, setEdit] = useState<CardRow | 'new' | null>(null);
  const [network, setNetwork] = useState<Network | ''>('');
  const [q, setQ] = useState('');

  const load = useCallback(async () => {
    try { setCards(await fetchCards()); } catch (err) { setError((err as Error).message); } finally { setLoading(false); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<unknown>) => {
    setError(''); setSuccess('');
    try { await work(); await load(); setSuccess(done); } catch (err) { setError((err as Error).message); }
  };
  const shown = useMemo(() => cards.filter((c) => (!network || c.network === network)
    && (!q.trim() || `${c.issuer} ${c.card_name} ${c.variant || ''}`.toLowerCase().includes(q.trim().toLowerCase()))), [cards, network, q]);
  const networks = [...new Set(cards.map((c) => c.network))];

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Cards"
        subtitle="Credit and debit cards that offers can name. A card gets its own page at /cards/… once it is shown and has a live, checked offer. Never enter card numbers."
        actions={<Button size="sm" onClick={() => setEdit('new')}><Plus className="w-4 h-4 mr-1.5" />Add card</Button>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-3 flex flex-wrap items-center gap-2">
        <input className={`${inputClass} max-w-xs`} placeholder="Search cards" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Search cards" />
        {['', ...networks].map((n) => (
          <button key={n || 'all'} type="button" onClick={() => setNetwork(n as Network | '')} aria-pressed={network === n}
            className={`rounded-full px-3 py-1 text-xs font-medium ${network === n ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            {n ? NETWORK_LABEL[n as Network] : 'All networks'}
          </button>
        ))}
      </div>

      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : shown.length === 0 ? (
          <EmptyState title={cards.length ? 'No card matches' : 'No cards yet'} body="Add a card with its issuing bank, network and name as the bank writes it. Then link offers to it under Card offers."
            action={<Button size="sm" onClick={() => setEdit('new')}><Plus className="w-4 h-4 mr-1.5" />Add card</Button>} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Card</th><th className={thClass}>Type</th><th className={thClass}>Offers</th><th className={thClass}>On the site</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {shown.map((c) => (
                  <tr key={c.id}>
                    <td className={tdClass}>
                      <p className="font-semibold text-gray-900">{c.issuer} · {c.card_name}{c.variant ? ` ${c.variant}` : ''}</p>
                      <p className="text-xs text-gray-500">/cards/{c.slug}</p>
                    </td>
                    <td className={tdClass}>
                      <div className="flex flex-wrap gap-1"><Chip tone="blue">{NETWORK_LABEL[c.network]}</Chip><Chip>{KIND_LABEL[c.kind]}</Chip></div>
                    </td>
                    <td className={tdClass}>
                      <div className="flex flex-wrap gap-1">
                        <Chip tone={c.live_offers ? 'green' : 'gray'}>{c.live_offers} live</Chip>
                        {c.offers > c.live_offers && <Chip>{c.offers - c.live_offers} not live</Chip>}
                      </div>
                    </td>
                    <td className={tdClass}>
                      <Chip tone={c.is_live ? (c.live_offers ? 'green' : 'amber') : 'gray'} title={c.is_live && !c.live_offers ? 'Shown, but its page appears only once it has a live, checked offer' : undefined}>
                        {c.is_live ? (c.live_offers ? 'Shown' : 'Shown, no offers yet') : 'Hidden'}
                      </Chip>
                    </td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${c.card_name}`} items={[
                        { label: 'Edit…', onSelect: () => setEdit(c) },
                        { label: c.is_live ? 'Hide from the site' : 'Show on the site', onSelect: () => run(`${c.card_name} is now ${c.is_live ? 'hidden' : 'shown'}.`, () => setCardLive(c.id, !c.is_live)) },
                        { label: "Open the bank's card page", disabled: !c.official_url, hint: 'No link added', onSelect: () => window.open(c.official_url!, '_blank', 'noopener,noreferrer') },
                        { label: 'Delete', danger: true, onSelect: () => { if (window.confirm(`Delete ${c.card_name}? Offers stay, but no longer name this card.`)) run('Card deleted.', () => deleteCard(c.id)); } },
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      {edit && <CardModal card={edit === 'new' ? null : edit} onClose={() => setEdit(null)} onSaved={async (n) => { setEdit(null); await load(); setSuccess(`${n} saved.`); }} />}
    </BenefitxLayout>
  );
}

function CardModal({ card, onClose, onSaved }: { card: CardRow | null; onClose: () => void; onSaved: (name: string) => void }) {
  const [f, setF] = useState<CardInput>(() => card
    ? { slug: card.slug, issuer: card.issuer, network: card.network, kind: card.kind, card_name: card.card_name, variant: card.variant, official_url: card.official_url, is_live: card.is_live }
    : { slug: '', issuer: '', network: 'visa', kind: 'credit', card_name: '', variant: null, official_url: null, is_live: false });
  const [touched, setTouched] = useState(!!card);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const set = <K extends keyof CardInput>(k: K, v: CardInput[K]) => setF((x) => ({ ...x, [k]: v }));
  const slug = touched ? f.slug : slugify(`${f.issuer} ${f.card_name} ${f.variant || ''} ${f.kind}`);
  const digits = (`${f.card_name}${f.variant || ''}`.match(/\d/g) || []).length;
  const urlOk = !f.official_url || /^https:\/\/[^\s/]+\.[^\s]+$/.test(f.official_url.trim());
  const valid = f.issuer.trim().length >= 2 && f.card_name.trim().length >= 2 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug) && slug.length >= 3 && digits < 12 && urlOk;
  const save = async () => {
    setSaving(true); setError('');
    try {
      await saveCard(card?.id || null, { ...f, slug, issuer: f.issuer.trim(), card_name: f.card_name.trim(), variant: f.variant?.trim() || null, official_url: f.official_url?.trim() || null });
      onSaved(f.card_name.trim());
    } catch (e) { setError((e as Error).message); setSaving(false); }
  };
  return (
    <Modal title={card ? `Edit ${card.card_name}` : 'Add card'} onClose={onClose} footer={<><Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} isLoading={saving} disabled={!valid}>Save</Button></>}>
      {error && <Notice kind="error">{error}</Notice>}
      <p className="mb-3 text-xs text-gray-600">Write the bank&apos;s name exactly as on its bank offers, so the card and bank pages link up. Never enter a card number.</p>
      <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
        <div><label className={labelClass} htmlFor="bx-c-issuer">Issuing bank</label><input id="bx-c-issuer" className={inputClass} maxLength={60} value={f.issuer} onChange={(e) => set('issuer', e.target.value)} autoFocus /></div>
        <div><label className={labelClass} htmlFor="bx-c-name">Card name</label><input id="bx-c-name" className={inputClass} maxLength={80} value={f.card_name} onChange={(e) => set('card_name', e.target.value)} placeholder="e.g. Platinum Rewards" /></div>
        <div><label className={labelClass} htmlFor="bx-c-variant">Variant (optional)</label><input id="bx-c-variant" className={inputClass} maxLength={60} value={f.variant || ''} onChange={(e) => set('variant', e.target.value)} placeholder="e.g. Signature, World, Select" /></div>
        <div><label className={labelClass} htmlFor="bx-c-net">Network</label>
          <select id="bx-c-net" className={inputClass} value={f.network} onChange={(e) => set('network', e.target.value as Network)}>{(Object.keys(NETWORK_LABEL) as Network[]).map((n) => <option key={n} value={n}>{NETWORK_LABEL[n]}</option>)}</select></div>
        <div><label className={labelClass} htmlFor="bx-c-kind">Type</label>
          <select id="bx-c-kind" className={inputClass} value={f.kind} onChange={(e) => set('kind', e.target.value as CardKind)}>{(Object.keys(KIND_LABEL) as CardKind[]).map((k) => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}</select></div>
        <div>
          <label className={labelClass} htmlFor="bx-c-slug">Page address</label>
          <div className="flex items-center"><span className="rounded-l-lg border border-r-0 border-gray-300 bg-gray-50 px-2 py-2 text-xs text-gray-500">/cards/</span>
            <input id="bx-c-slug" className={`${inputClass} rounded-l-none`} value={slug} onChange={(e) => { setTouched(true); set('slug', e.target.value.toLowerCase()); }} /></div>
          {card && <p className="mt-1 text-xs text-amber-700">Changing this breaks links to the old address.</p>}
        </div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bx-c-url">The bank&apos;s page for this card (optional)</label>
          <input id="bx-c-url" className={inputClass} maxLength={500} value={f.official_url || ''} onChange={(e) => set('official_url', e.target.value)} placeholder="https://…" />
          {!urlOk && <p className="mt-1 text-xs text-red-600">Use the full https:// address.</p>}</div>
        {digits >= 12 && <p className="md:col-span-2 text-xs text-red-600">That looks like a card number. Card numbers are never stored.</p>}
        <label className="flex items-center gap-2 text-sm text-gray-700"><input type="checkbox" checked={f.is_live} onChange={(e) => set('is_live', e.target.checked)} />Show on the site</label>
      </div>
    </Modal>
  );
}
