import { useCallback, useEffect, useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Search, Upload } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { formatDate } from './benefitxApi';
import {
  OUTCOME_TEXT, fetchCbEvents, fetchCbNetworks, fetchCbTxns, importCbRows, parseCsv, payAllConfirmed, setCbTxn,
  type CbEvent, type CbImportResult, type CbImportRow, type CbNetwork, type CbStatus, type CbTxn, type CbTxnList,
} from './cashbackApi';
import { CashbackNetworks } from './CashbackNetworks';
import { CashbackProgrammes } from './CashbackProgrammes';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

type Tab = 'transactions' | 'programmes' | 'networks';
const TABS: { id: Tab; label: string }[] = [
  { id: 'transactions', label: 'Transactions' }, { id: 'programmes', label: 'Programmes' }, { id: 'networks', label: 'Networks' },
];
const STATUS: Record<CbStatus, { label: string; tone: 'amber' | 'blue' | 'green' | 'red' }> = {
  pending: { label: 'Pending', tone: 'amber' }, confirmed: { label: 'Confirmed', tone: 'blue' },
  paid: { label: 'Paid as points', tone: 'green' }, rejected: { label: 'Rejected', tone: 'red' },
};
const rupees = (n: number | null) => (n == null ? '—' : `₹${Number(n).toLocaleString('en-IN')}`);

export function BenefitxCashback() {
  const [params, setParams] = useSearchParams();
  const tab = (TABS.find((t) => t.id === params.get('tab'))?.id || 'transactions') as Tab;
  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Cashback"
        subtitle="Affiliate cashback paid to members as BenefitX points. Networks report orders; you confirm, reject and pay them. No money leaves BenefitX here."
      />
      <div className="mb-4 flex gap-2" role="tablist" aria-label="Cashback sections">
        {TABS.map((t) => (
          <button key={t.id} type="button" role="tab" aria-selected={tab === t.id} onClick={() => setParams(t.id === 'transactions' ? {} : { tab: t.id })}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold ${tab === t.id ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            {t.label}
          </button>
        ))}
      </div>
      {tab === 'transactions' && <Transactions />}
      {tab === 'programmes' && <CashbackProgrammes />}
      {tab === 'networks' && <CashbackNetworks />}
    </BenefitxLayout>
  );
}

function Transactions() {
  const [data, setData] = useState<CbTxnList | null>(null);
  const [networks, setNetworks] = useState<CbNetwork[]>([]);
  const [filter, setFilter] = useState<CbStatus | null>(null);
  const [q, setQ] = useState('');
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [reject, setReject] = useState<CbTxn | null>(null);
  const [history, setHistory] = useState<CbTxn | null>(null);
  const [importing, setImporting] = useState(false);

  const load = useCallback(async () => {
    try {
      const [t, n] = await Promise.all([fetchCbTxns(filter), fetchCbNetworks()]);
      setData(t); setNetworks(n.networks);
    } catch (err) { setError((err as Error).message); }
  }, [filter]);
  useEffect(() => { load(); }, [load]);

  const run = async (work: () => Promise<string>) => {
    setError(''); setSuccess('');
    try { setSuccess(await work()); await load(); } catch (err) { setError((err as Error).message); }
  };
  const act = (t: CbTxn, action: 'confirm' | 'pay') => run(async () => {
    const out = await setCbTxn(t.id, action);
    return `${t.network_txn_id}: ${OUTCOME_TEXT[out] || out}.`;
  });

  const list = useMemo(() => (data?.items || []).filter((t) => {
    if (!q) return true;
    const s = q.toLowerCase();
    return [t.network_txn_id, t.member_email, t.brand_name, t.network, t.click_id].some((x) => x?.toLowerCase().includes(s));
  }), [data, q]);
  const c = data?.counts || {}, p = data?.points || {};
  const payable = data?.items.filter((t) => t.status === 'confirmed' && t.member_email).length ?? 0;

  return (
    <>
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      <div className="mb-4 grid grid-cols-2 gap-3 md:grid-cols-4">
        {(['pending', 'confirmed', 'paid', 'rejected'] as CbStatus[]).map((s) => (
          <Card key={s}>
            <p className="text-xs text-gray-500">{STATUS[s].label}</p>
            <p className="mt-1 text-xl font-bold text-gray-900">{(c[s] ?? 0).toLocaleString('en-IN')}</p>
            <p className="mt-0.5 text-xs text-gray-500">{(p[s] ?? 0).toLocaleString('en-IN')} points</p>
          </Card>
        ))}
      </div>

      <div className="mb-3 flex flex-wrap items-center gap-2">
        <div className="relative w-full max-w-xs">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
          <input className={`${inputClass} pl-9`} placeholder="Order id, member, brand" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Search transactions" />
        </div>
        {([null, 'pending', 'confirmed', 'paid', 'rejected'] as (CbStatus | null)[]).map((f) => (
          <button key={f || 'all'} type="button" onClick={() => setFilter(f)} aria-pressed={filter === f}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold ${filter === f ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            {f ? STATUS[f].label : 'All'}
          </button>
        ))}
        <div className="ml-auto flex gap-2">
          <Button variant="secondary" size="sm" onClick={() => setImporting(true)} disabled={!networks.length}><Upload className="mr-1 h-4 w-4" />Add or import</Button>
          <Button size="sm" disabled={!payable} onClick={() => {
            if (window.confirm(`Pay every confirmed transaction with a member as BenefitX points? This adds points to members' balances and cannot be undone here.`))
              run(async () => `${await payAllConfirmed()} transaction(s) paid as points.`);
          }}>Pay confirmed as points</Button>
        </div>
      </div>

      <Card padding="none">
        {!data ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : list.length === 0 ? (
          <EmptyState title={data.items.length ? 'No transactions match' : 'No transactions yet'}
            body={data.items.length ? 'Try another search or filter.' : 'They appear when a network sends a postback, or when you add or import them.'} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Order</th><th className={thClass}>Member</th><th className={thClass}>Amounts</th>
                <th className={thClass}>Points</th><th className={thClass}>Status</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {list.map((t) => (
                  <tr key={t.id}>
                    <td className={tdClass}>
                      <p className="font-semibold text-gray-900">{t.brand_name || 'Unknown brand'}</p>
                      <p className="font-mono text-xs text-gray-500">{t.network_txn_id}</p>
                      <div className="mt-1 flex flex-wrap gap-1">
                        <Chip tone={t.network_demo ? 'gray' : 'teal'}>{t.network}{t.network_demo ? ' (demo)' : ''}</Chip>
                        <Chip>{t.source === 'postback' ? 'Postback' : t.source === 'csv' ? 'CSV' : t.source === 'demo' ? 'Demo' : 'Manual'}</Chip>
                      </div>
                    </td>
                    <td className={tdClass}>
                      {t.member_email ? <span className="break-all">{t.member_email}</span> : <Chip tone="amber" title="The click id was not found, so points cannot be paid">No member</Chip>}
                      <p className="text-xs text-gray-500">{formatDate(t.occurred_at)}</p>
                    </td>
                    <td className={tdClass}>
                      <p>Order {rupees(t.order_amount)}</p>
                      <p className="text-xs text-gray-500">Commission {rupees(t.commission)}</p>
                    </td>
                    <td className={`${tdClass} font-mono`}>{t.points.toLocaleString('en-IN')}</td>
                    <td className={tdClass}>
                      <Chip tone={STATUS[t.status].tone}>{STATUS[t.status].label}</Chip>
                      {t.status_note && <p className="mt-1 max-w-[220px] text-xs text-gray-500">{t.status_note}</p>}
                      {t.paid_at && <p className="mt-1 text-xs text-gray-500">Paid {formatDate(t.paid_at)}</p>}
                    </td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${t.network_txn_id}`} items={[
                        { label: 'Confirm', onSelect: () => act(t, 'confirm'), disabled: t.status !== 'pending', hint: 'Only pending orders' },
                        { label: 'Pay as points', onSelect: () => act(t, 'pay'), disabled: t.status !== 'confirmed' || !t.member_email, hint: t.member_email ? 'Confirm it first' : 'No member to pay' },
                        { label: 'Reject…', onSelect: () => setReject(t), danger: true, disabled: t.status === 'paid' || t.status === 'rejected', hint: 'Paid and rejected are final' },
                        { label: 'History', onSelect: () => setHistory(t) },
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      <p className="mt-3 text-xs text-gray-500">Paying adds points to the member's balance once per order. Paid is final: if a network reverses a paid order later, it is noted in History for you to handle with a points adjustment.</p>

      {reject && <RejectTxn t={reject} onClose={() => setReject(null)} onDone={(msg) => { setReject(null); setSuccess(msg); load(); }} />}
      {history && <History t={history} onClose={() => setHistory(null)} />}
      {importing && <ImportTxns networks={networks} onClose={() => setImporting(false)} onDone={(msg) => { setImporting(false); setSuccess(msg); load(); }} />}
    </>
  );
}

function RejectTxn({ t, onClose, onDone }: { t: CbTxn; onClose: () => void; onDone: (msg: string) => void }) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const save = async () => {
    setBusy(true); setErr('');
    try { const out = await setCbTxn(t.id, 'reject', note); onDone(`${t.network_txn_id}: ${OUTCOME_TEXT[out] || out}.`); }
    catch (e) { setErr((e as Error).message); setBusy(false); }
  };
  return (
    <Modal title={`Reject ${t.network_txn_id}`} onClose={onClose}
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button variant="danger" size="sm" onClick={save} disabled={busy || note.trim().length < 3}>{busy ? 'Saving…' : 'Reject'}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      <label className={labelClass} htmlFor="cb-reason">Reason <span className="font-normal text-gray-400">(the member sees this)</span></label>
      <input id="cb-reason" className={inputClass} maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Order returned" />
    </Modal>
  );
}

function History({ t, onClose }: { t: CbTxn; onClose: () => void }) {
  const [rows, setRows] = useState<CbEvent[] | null>(null);
  const [err, setErr] = useState('');
  useEffect(() => { fetchCbEvents(t.id).then(setRows).catch((e) => setErr((e as Error).message)); }, [t.id]);
  return (
    <Modal title={`History: ${t.network_txn_id}`} onClose={onClose} wide>
      {err && <Notice kind="error">{err}</Notice>}
      {!rows ? <p className="text-sm text-gray-500">Loading…</p> : (
        <ol className="space-y-2">
          {rows.map((e, i) => (
            <li key={i} className="rounded-lg border border-gray-200 px-3 py-2 text-sm">
              <div className="flex flex-wrap items-center gap-2">
                <span className="font-semibold text-gray-900">{e.from ? `${e.from} → ${e.to}` : `Recorded as ${e.to}`}</span>
                {e.points != null && <Chip>{e.points} points</Chip>}
                <Chip tone="gray">{e.actor === 'network' ? 'Network' : e.actor === 'admin' ? e.by || 'Admin' : 'System'}</Chip>
                <span className="ml-auto text-xs text-gray-500">{new Date(e.at).toLocaleString('en-IN')}</span>
              </div>
              {e.note && <p className="mt-1 text-xs text-gray-600">{e.note}</p>}
            </li>
          ))}
        </ol>
      )}
    </Modal>
  );
}

const SAMPLE = 'txn,click,email,brand,status,amount,commission,points,date,note\nORD-1001,,member@company.example,Demo Books,pending,650,45,,2026-12-20,\n';

function ImportTxns({ networks, onClose, onDone }: { networks: CbNetwork[]; onClose: () => void; onDone: (msg: string) => void }) {
  const [network, setNetwork] = useState(networks[0]?.id || '');
  const [mode, setMode] = useState<'one' | 'csv'>('one');
  const [one, setOne] = useState<CbImportRow>({ txn: '', email: '', brand: '', status: 'pending', amount: '', commission: '', points: '', note: '' });
  const [rows, setRows] = useState<CbImportRow[]>([]);
  const [result, setResult] = useState<CbImportResult | null>(null);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const set = (k: keyof CbImportRow) => (e: { target: { value: string } }) => setOne({ ...one, [k]: e.target.value });

  const readFile = async (file: File | undefined) => {
    setErr(''); setRows([]); setResult(null);
    if (!file) return;
    if (file.size > 1_000_000) { setErr('The file is over 1 MB.'); return; }
    const parsed = parseCsv(await file.text());
    if (parsed.error) setErr(parsed.error); else setRows(parsed.rows);
  };
  const send = async () => {
    setErr(''); setBusy(true);
    try {
      const r = await importCbRows(network, mode === 'one' ? [one] : rows, mode === 'one' ? 'manual' : 'csv');
      setResult(r);
      const summary = Object.entries(r.counts).map(([k, n]) => `${n} ${OUTCOME_TEXT[k] || k}`).join(', ');
      if (!r.problems.length) onDone(`${r.rows} row(s): ${summary}.`);
    } catch (e) { setErr((e as Error).message); }
    setBusy(false);
  };
  const ready = network && (mode === 'one' ? one.txn.trim() && one.email?.trim() : rows.length > 0);

  return (
    <Modal title="Add or import conversions" onClose={onClose} wide
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Close</Button><Button size="sm" onClick={send} disabled={busy || !ready}>{busy ? 'Saving…' : mode === 'one' ? 'Add' : `Import ${rows.length} row(s)`}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      {result && result.problems.length > 0 && (
        <Notice kind="error">
          <p>{result.rows} row(s) read: {Object.entries(result.counts).map(([k, n]) => `${n} ${OUTCOME_TEXT[k] || k}`).join(', ')}.</p>
          <ul className="mt-1 list-disc pl-5">{result.problems.map((p) => <li key={p.row}>Row {p.row}: {p.problem}</li>)}</ul>
        </Notice>
      )}
      <div className="grid gap-4 md:grid-cols-2">
        <div>
          <label className={labelClass} htmlFor="cb-net">Network</label>
          <select id="cb-net" className={inputClass} value={network} onChange={(e) => setNetwork(e.target.value)}>
            {networks.map((n) => <option key={n.id} value={n.id}>{n.name}{n.is_demo ? ' (demo)' : ''}</option>)}
          </select>
        </div>
        <div>
          <p className={labelClass}>How</p>
          <div className="flex gap-2">
            {(['one', 'csv'] as const).map((m) => (
              <button key={m} type="button" onClick={() => setMode(m)} aria-pressed={mode === m}
                className={`rounded-full px-3 py-1.5 text-xs font-semibold ${mode === m ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
                {m === 'one' ? 'One order' : 'CSV file'}
              </button>
            ))}
          </div>
        </div>
      </div>
      {mode === 'one' ? (
        <div className="mt-4 grid gap-3 md:grid-cols-2">
          <div><label className={labelClass} htmlFor="cb-txn">Network's order id</label><input id="cb-txn" className={inputClass} maxLength={100} value={one.txn} onChange={set('txn')} /></div>
          <div><label className={labelClass} htmlFor="cb-email">Member's verified email</label><input id="cb-email" className={inputClass} value={one.email} onChange={set('email')} /></div>
          <div><label className={labelClass} htmlFor="cb-brand">Brand <span className="font-normal text-gray-400">(matches a programme on this network)</span></label><input id="cb-brand" className={inputClass} value={one.brand} onChange={set('brand')} /></div>
          <div><label className={labelClass} htmlFor="cb-status">Status</label>
            <select id="cb-status" className={inputClass} value={one.status} onChange={set('status')}><option value="pending">Pending</option><option value="confirmed">Confirmed</option><option value="rejected">Rejected</option></select></div>
          <div><label className={labelClass} htmlFor="cb-amt">Order value (₹)</label><input id="cb-amt" className={inputClass} inputMode="decimal" value={one.amount} onChange={set('amount')} /></div>
          <div><label className={labelClass} htmlFor="cb-com">Commission to BenefitX (₹)</label><input id="cb-com" className={inputClass} inputMode="decimal" value={one.commission} onChange={set('commission')} /></div>
          <div><label className={labelClass} htmlFor="cb-pts">Points <span className="font-normal text-gray-400">(blank = from the programme's rate)</span></label><input id="cb-pts" className={inputClass} inputMode="numeric" value={one.points} onChange={set('points')} /></div>
          <div><label className={labelClass} htmlFor="cb-note">Note</label><input id="cb-note" className={inputClass} maxLength={300} value={one.note} onChange={set('note')} /></div>
        </div>
      ) : (
        <div className="mt-4">
          <label className="flex cursor-pointer items-center justify-center gap-1.5 rounded-lg border border-dashed border-gray-300 px-3 py-6 text-sm font-medium text-gray-700 hover:bg-gray-50">
            <Upload className="h-4 w-4" />{rows.length ? `${rows.length} row(s) ready` : 'Choose a CSV file'}
            <input type="file" accept=".csv,text/csv" className="sr-only" onChange={(e) => readFile(e.target.files?.[0])} />
          </label>
          <p className="mt-2 text-xs text-gray-500">Columns: <code>txn</code> and <code>status</code> (pending, confirmed or rejected) are required; then <code>click</code> (the click id the network sends back) or <code>email</code> + <code>brand</code>, and optionally <code>amount</code>, <code>commission</code>, <code>points</code>, <code>date</code>, <code>note</code>. Up to 2,000 rows. Rows already imported are left as they are, so the same file can be imported twice safely.</p>
          <a className="mt-1 inline-block text-xs font-medium text-blue-700 underline" download="cashback-template.csv" href={`data:text/csv;charset=utf-8,${encodeURIComponent(SAMPLE)}`}>Download a template</a>
        </div>
      )}
    </Modal>
  );
}
