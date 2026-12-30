import { useCallback, useEffect, useState } from 'react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { SITE, fetchCbNetworks, saveCbNetwork, saveCbPointsPerRupee, secretEnvName, type CbNetwork, type CbNetworkInput } from './cashbackApi';
import { Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

/** Adapters the BenefitX site has code for (lib/cashback/adapters.ts). A network needs one to take postbacks. */
const ADAPTERS = [
  { id: 'manual', label: 'Manual entry / CSV import (no postbacks)' },
  { id: 'demo', label: 'Demo network (staging only)' },
];
const toInput = (n: CbNetwork): CbNetworkInput => ({ id: n.id, slug: n.slug, name: n.name, adapter: n.adapter, postback_on: n.postback_on, is_demo: n.is_demo, is_active: n.is_active, notes: n.notes || '' });

export function CashbackNetworks() {
  const [rows, setRows] = useState<CbNetwork[] | null>(null);
  const [ppr, setPpr] = useState('1');
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [edit, setEdit] = useState<CbNetworkInput | null>(null);
  const [info, setInfo] = useState<CbNetwork | null>(null);

  const load = useCallback(async () => {
    try { const r = await fetchCbNetworks(); setRows(r.networks); setPpr(String(r.points_per_rupee)); }
    catch (err) { setError((err as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (msg: string, work: () => Promise<unknown>) => {
    setError(''); setSuccess('');
    try { await work(); setSuccess(msg); await load(); } catch (err) { setError((err as Error).message); }
  };

  return (
    <>
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <Card className="mb-4">
        <div className="flex flex-wrap items-end gap-3">
          <div>
            <label className={labelClass} htmlFor="cb-ppr">Points for each ₹1 of cashback</label>
            <input id="cb-ppr" className={`${inputClass} w-32`} inputMode="decimal" value={ppr} onChange={(e) => setPpr(e.target.value)} />
          </div>
          <Button size="sm" variant="secondary" onClick={() => run('Points per rupee saved.', () => saveCbPointsPerRupee(Number(ppr)))}>Save</Button>
          <p className="max-w-lg text-xs text-gray-500">Used to turn a programme's rate into points when an order is reported. Changing it does not change orders already recorded.</p>
        </div>
      </Card>

      <div className="mb-3 flex items-center justify-between gap-2">
        <p className="text-sm text-gray-500">An affiliate network BenefitX has an account with. Postbacks need the network's secret set on the site first.</p>
        <Button size="sm" onClick={() => setEdit({ id: null, slug: '', name: '', adapter: 'manual', postback_on: false, is_demo: false, is_active: true, notes: '' })}>Add network</Button>
      </div>
      <Card padding="none">
        {!rows ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : rows.length === 0 ? (
          <EmptyState title="No networks yet" body="Add one once its publisher account is approved. Until then the manual adapter lets you enter conversions by hand." />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Network</th><th className={thClass}>Postbacks</th><th className={thClass}>Use</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {rows.map((n) => (
                  <tr key={n.id}>
                    <td className={tdClass}>
                      <p className="font-semibold text-gray-900">{n.name}</p>
                      <p className="font-mono text-xs text-gray-500">{n.slug} · adapter {n.adapter}</p>
                      <div className="mt-1 flex flex-wrap gap-1">
                        {n.is_active ? <Chip tone="green">On</Chip> : <Chip>Off</Chip>}
                        {n.is_demo && <Chip tone="gray">Demo</Chip>}
                      </div>
                    </td>
                    <td className={tdClass}>
                      {n.postback_on ? <Chip tone="blue">Accepting</Chip> : <Chip>Off</Chip>}
                      <p className="mt-1 text-xs text-gray-500">{n.postbacks_24h} in 24 h{n.last_postback ? ` · last ${new Date(n.last_postback).toLocaleString('en-IN')}` : ''}</p>
                    </td>
                    <td className={tdClass}><p>{n.programmes} programme(s)</p><p className="text-xs text-gray-500">{n.pending} pending</p></td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${n.name}`} items={[
                        { label: 'Edit…', onSelect: () => setEdit(toInput(n)) },
                        { label: 'Postback setup', onSelect: () => setInfo(n) },
                        { label: n.postback_on ? 'Stop postbacks' : 'Accept postbacks', onSelect: () => run(`${n.name} postbacks ${n.postback_on ? 'stopped' : 'on'}.`, () => saveCbNetwork({ ...toInput(n), postback_on: !n.postback_on })), disabled: n.adapter === 'manual', hint: 'Manual networks take no postbacks' },
                        { label: n.is_active ? 'Switch off' : 'Switch on', danger: n.is_active, onSelect: () => run(`${n.name} switched ${n.is_active ? 'off' : 'on'}.`, () => saveCbNetwork({ ...toInput(n), is_active: !n.is_active })) },
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      <p className="mt-3 text-xs text-gray-500">Switching a network off hides its programmes from the site and stops its postbacks.</p>

      {edit && <EditNetwork v0={edit} onClose={() => setEdit(null)} onSaved={(name) => { setEdit(null); setSuccess(`${name} saved.`); load(); }} />}
      {info && (
        <Modal title={`${info.name}: postback setup`} onClose={() => setInfo(null)} wide>
          <ol className="list-decimal space-y-2 pl-5 text-sm text-gray-700">
            <li>In Netlify, add the environment variable <code className="font-mono">{secretEnvName(info.slug)}</code> with a long random value (24+ characters). Never paste it here.</li>
            <li>In the network's dashboard, set the postback URL to <code className="break-all font-mono">{SITE}/api/cashback/postback/{info.slug}</code>{info.adapter === 'demo' ? ' (signed with that secret).' : ' with the network\'s macros for order id, sub-ID, status and amount, plus ?token= and the same secret, unless the network can sign requests.'}</li>
            <li>The site needs an adapter named <code className="font-mono">{info.adapter}</code> in <code className="font-mono">lib/cashback/adapters.ts</code> that reads this network's fields.</li>
            <li>Switch <b>Accept postbacks</b> on. Until all of this is done, postbacks are ignored.</li>
          </ol>
        </Modal>
      )}
    </>
  );
}

function EditNetwork({ v0, onClose, onSaved }: { v0: CbNetworkInput; onClose: () => void; onSaved: (name: string) => void }) {
  const [v, setV] = useState(v0);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const save = async () => {
    setErr('');
    if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(v.slug) || v.slug.length > 40) return setErr('Slug: lowercase letters, numbers and dashes, e.g. cuelinks.');
    if (v.name.trim().length < 2) return setErr('Enter a name.');
    if (!/^[a-z0-9_]{2,30}$/.test(v.adapter)) return setErr('Adapter: lowercase letters, numbers and underscores.');
    setBusy(true);
    try { await saveCbNetwork(v); onSaved(v.name.trim()); } catch (e) { setErr((e as Error).message); setBusy(false); }
  };
  const known = ADAPTERS.some((a) => a.id === v.adapter);
  return (
    <Modal title={v.id ? `Edit ${v0.name}` : 'Add network'} onClose={onClose}
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} disabled={busy}>{busy ? 'Saving…' : 'Save'}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      <div className="space-y-3">
        <div><label className={labelClass} htmlFor="nw-name">Name</label><input id="nw-name" className={inputClass} maxLength={60} value={v.name} onChange={(e) => setV({ ...v, name: e.target.value })} /></div>
        <div><label className={labelClass} htmlFor="nw-slug">Slug <span className="font-normal text-gray-400">(in the postback URL; normally the adapter id)</span></label><input id="nw-slug" className={`${inputClass} font-mono`} maxLength={40} value={v.slug} onChange={(e) => setV({ ...v, slug: e.target.value.toLowerCase() })} /></div>
        <div>
          <label className={labelClass} htmlFor="nw-ad">Adapter</label>
          <select id="nw-ad" className={inputClass} value={known ? v.adapter : '_other'} onChange={(e) => setV({ ...v, adapter: e.target.value === '_other' ? '' : e.target.value })}>
            {ADAPTERS.map((a) => <option key={a.id} value={a.id}>{a.label}</option>)}
            <option value="_other">Another adapter added to the site…</option>
          </select>
          {!known && <input className={`${inputClass} mt-2 font-mono`} placeholder="adapter id, e.g. cuelinks" value={v.adapter} onChange={(e) => setV({ ...v, adapter: e.target.value.toLowerCase() })} />}
        </div>
        <label className="flex items-center gap-2 text-sm text-gray-700"><input type="checkbox" checked={v.is_demo} onChange={(e) => setV({ ...v, is_demo: e.target.checked })} />Demo network (staging only; hidden on the live site)</label>
        <label className="flex items-center gap-2 text-sm text-gray-700"><input type="checkbox" checked={v.is_active} onChange={(e) => setV({ ...v, is_active: e.target.checked })} />On</label>
        <div><label className={labelClass} htmlFor="nw-notes">Notes <span className="font-normal text-gray-400">(account, contact, payout terms; no keys or passwords)</span></label><textarea id="nw-notes" className={`${inputClass} min-h-[70px]`} maxLength={500} value={v.notes} onChange={(e) => setV({ ...v, notes: e.target.value })} /></div>
      </div>
    </Modal>
  );
}
