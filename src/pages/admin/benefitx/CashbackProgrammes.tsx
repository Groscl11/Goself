import { useCallback, useEffect, useState } from 'react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { formatDate } from './benefitxApi';
import { SITE, fetchCbNetworks, fetchCbProgrammes, rateText, saveCbProgramme, type CbNetwork, type CbProgramme, type CbProgrammeInput } from './cashbackApi';
import { Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const URL_OK = /^https:\/\/[a-z0-9.-]+\.[a-z]{2,}(\/|\?)\S*$/;
const slug = (s: string) => s.toLowerCase().replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
const toInput = (p: CbProgramme): CbProgrammeInput => ({
  id: p.id, network_id: p.network_id, brand_name: p.brand_name, tracking_url: p.tracking_url, rate_type: p.rate_type,
  rate_value: String(p.rate_value), rate_upto: p.rate_upto, valid_from: p.valid_from, valid_until: p.valid_until || '', terms: p.terms || '', is_active: p.is_active,
});

/** One brand on one network: its tracking link and the cashback rate members are shown. */
export function CashbackProgrammes() {
  const [rows, setRows] = useState<CbProgramme[] | null>(null);
  const [networks, setNetworks] = useState<CbNetwork[]>([]);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [edit, setEdit] = useState<CbProgrammeInput | null>(null);

  const load = useCallback(async () => {
    try { const [p, n] = await Promise.all([fetchCbProgrammes(), fetchCbNetworks()]); setRows(p); setNetworks(n.networks); }
    catch (err) { setError((err as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const toggle = async (p: CbProgramme) => {
    setError(''); setSuccess('');
    try { await saveCbProgramme({ ...toInput(p), is_active: !p.is_active }); setSuccess(`${p.brand_name} ${p.is_active ? 'switched off' : 'switched on'}.`); await load(); }
    catch (err) { setError((err as Error).message); }
  };
  const blank = (): CbProgrammeInput => ({ id: null, network_id: networks[0]?.id || '', brand_name: '', tracking_url: '', rate_type: 'percent', rate_value: '', rate_upto: false, valid_from: '', valid_until: '', terms: '', is_active: true });

  return (
    <>
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      <div className="mb-3 flex items-center justify-between gap-2">
        <p className="text-sm text-gray-500">The rate here is what members are told they get, as points. Enter only rates the network has agreed for the brand.</p>
        <Button size="sm" onClick={() => setEdit(blank())} disabled={!networks.length}>Add programme</Button>
      </div>
      <Card padding="none">
        {!rows ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : rows.length === 0 ? (
          <EmptyState title="No programmes yet" body={networks.length ? 'Add a brand once its affiliate programme is approved on a network.' : 'Add a network first.'} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Brand</th><th className={thClass}>Cashback</th><th className={thClass}>Dates</th><th className={thClass}>Activity</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {rows.map((p) => (
                  <tr key={p.id}>
                    <td className={tdClass}>
                      <p className="font-semibold text-gray-900">{p.brand_name}</p>
                      <div className="mt-1 flex flex-wrap gap-1">
                        <Chip tone={p.network_demo ? 'gray' : 'teal'}>{p.network}{p.network_demo ? ' (demo)' : ''}</Chip>
                        {p.live ? <Chip tone="green">Live on the site</Chip> : <Chip tone="amber" title="Off, outside its dates, or its network is off">Not live</Chip>}
                      </div>
                    </td>
                    <td className={tdClass}>
                      <p className="font-semibold">{rateText(p)}{p.rate_type === 'percent' ? ' of order' : ' per order'}</p>
                      <p className="max-w-[240px] truncate text-xs text-gray-500" title={p.terms || ''}>{p.terms || 'No terms'}</p>
                    </td>
                    <td className={tdClass}>{formatDate(p.valid_from)} – {p.valid_until ? formatDate(p.valid_until) : 'no end'}</td>
                    <td className={tdClass}><p>{p.clicks_30d} clicks (30 days)</p><p className="text-xs text-gray-500">{p.txns} transactions</p></td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${p.brand_name}`} items={[
                        { label: 'Edit…', onSelect: () => setEdit(toInput(p)) },
                        { label: p.is_active ? 'Switch off' : 'Switch on', onSelect: () => toggle(p), danger: p.is_active },
                        ...(p.live ? [{ label: 'Open brand page', onSelect: () => window.open(`${SITE}/brands/${p.brand_slug}#cashback`, '_blank', 'noopener') }] : []),
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      {edit && <EditProgramme v0={edit} networks={networks} onClose={() => setEdit(null)} onSaved={(name) => { setEdit(null); setSuccess(`${name} saved.`); load(); }} />}
    </>
  );
}

function EditProgramme({ v0, networks, onClose, onSaved }: { v0: CbProgrammeInput; networks: CbNetwork[]; onClose: () => void; onSaved: (name: string) => void }) {
  const [v, setV] = useState(v0);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const net = networks.find((n) => n.id === v.network_id);
  const set = (k: keyof CbProgrammeInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value });

  const save = async () => {
    setErr('');
    const url = v.tracking_url.trim(), rate = Number(v.rate_value);
    if (v.brand_name.trim().length < 2) return setErr('Enter the brand name exactly as it appears on the site.');
    if (!url.includes('{click_id}')) return setErr('The tracking link must contain {click_id} where the network takes its sub-ID.');
    if (!(net?.is_demo && url === '/cashback/demo/{click_id}') && !URL_OK.test(url)) return setErr('The tracking link must start with https://.');
    if (!(rate > 0) || (v.rate_type === 'percent' && rate > 100)) return setErr('Enter a rate above 0 (at most 100 for a percent).');
    setBusy(true);
    try { await saveCbProgramme(v); onSaved(v.brand_name.trim()); } catch (e) { setErr((e as Error).message); setBusy(false); }
  };

  return (
    <Modal title={v.id ? `Edit ${v0.brand_name}` : 'Add programme'} onClose={onClose} wide
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} disabled={busy}>{busy ? 'Saving…' : 'Save'}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      <div className="grid gap-3 md:grid-cols-2">
        <div>
          <label className={labelClass} htmlFor="pg-net">Network</label>
          <select id="pg-net" className={inputClass} value={v.network_id} onChange={set('network_id')}>
            {networks.map((n) => <option key={n.id} value={n.id}>{n.name}{n.is_demo ? ' (demo)' : ''}</option>)}
          </select>
        </div>
        <div>
          <label className={labelClass} htmlFor="pg-brand">Brand <span className="font-normal text-gray-400">(as on the site)</span></label>
          <input id="pg-brand" className={inputClass} maxLength={80} value={v.brand_name} onChange={set('brand_name')} />
          {v.brand_name.trim() && <p className="mt-1 text-xs text-gray-500">Shows on /brands/{slug(v.brand_name)}</p>}
        </div>
        <div className="md:col-span-2">
          <label className={labelClass} htmlFor="pg-url">Tracking link</label>
          <input id="pg-url" className={`${inputClass} font-mono`} maxLength={1000} value={v.tracking_url} onChange={set('tracking_url')}
            placeholder={net?.is_demo ? '/cashback/demo/{click_id}' : 'https://network.example/track?...&subid={click_id}'} />
          <p className="mt-1 text-xs text-gray-500">Paste the deep link from the network and put <code>{'{click_id}'}</code> in its sub-ID parameter. The site replaces it with a random id per click; never put an email or member id in it.{net?.is_demo ? ' Demo networks use /cashback/demo/{click_id}.' : ''}</p>
        </div>
        <div>
          <label className={labelClass} htmlFor="pg-type">Cashback type</label>
          <select id="pg-type" className={inputClass} value={v.rate_type} onChange={set('rate_type')}><option value="percent">Percent of order value</option><option value="flat">Flat ₹ per order</option></select>
        </div>
        <div>
          <label className={labelClass} htmlFor="pg-rate">{v.rate_type === 'percent' ? 'Percent' : 'Rupees'} shown to members</label>
          <input id="pg-rate" className={inputClass} inputMode="decimal" value={v.rate_value} onChange={set('rate_value')} />
          <label className="mt-1 flex items-center gap-2 text-xs text-gray-700"><input type="checkbox" checked={v.rate_upto} onChange={(e) => setV({ ...v, rate_upto: e.target.checked })} />Say "Up to" (rate differs by category)</label>
        </div>
        <div><label className={labelClass} htmlFor="pg-from">Valid from</label><input id="pg-from" type="date" className={inputClass} value={v.valid_from} onChange={set('valid_from')} /></div>
        <div><label className={labelClass} htmlFor="pg-until">Valid until <span className="font-normal text-gray-400">(optional)</span></label><input id="pg-until" type="date" className={inputClass} value={v.valid_until} onChange={set('valid_until')} /></div>
        <div className="md:col-span-2">
          <label className={labelClass} htmlFor="pg-terms">Terms shown to members</label>
          <textarea id="pg-terms" className={`${inputClass} min-h-[90px]`} maxLength={1500} value={v.terms} onChange={set('terms')} placeholder="Copy the brand's exclusions from the network: categories, payment methods, returns." />
        </div>
        <label className="flex items-center gap-2 text-sm text-gray-700"><input type="checkbox" checked={v.is_active} onChange={(e) => setV({ ...v, is_active: e.target.checked })} />Live on the site (within its dates)</label>
      </div>
    </Modal>
  );
}
