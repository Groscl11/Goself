import { useCallback, useEffect, useState } from 'react';
import { Mail } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import {
  addTicketNote, fetchTicket, fetchTickets, formatDate, setTicketStatus,
  type TicketDetail, type TicketInbox, type TicketKind, type TicketRow, type TicketStatus,
} from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const n = (v: number | undefined | null) => (v ?? 0).toLocaleString('en-IN');
const KIND: Record<TicketKind, { label: string; tone: 'blue' | 'teal' | 'amber' }> = {
  support: { label: 'Customer question', tone: 'blue' },
  partnership: { label: 'Partnership', tone: 'teal' },
  creator: { label: 'Creator or affiliate', tone: 'amber' },
  employer: { label: 'HR request', tone: 'blue' },
  placement: { label: 'Feature request', tone: 'amber' },
};
const STATUS: Record<TicketStatus, { label: string; tone: 'amber' | 'blue' | 'green' | 'gray' }> = {
  open: { label: 'New', tone: 'amber' },
  in_progress: { label: 'In progress', tone: 'blue' },
  resolved: { label: 'Resolved', tone: 'green' },
  spam: { label: 'Spam', tone: 'gray' },
};
const DETAIL_LABEL: Record<string, string> = {
  offer_link: 'Offer page', website: 'Website', role: 'Role', platform: 'Main platform', profile: 'Profile or site', audience: 'Audience size', city: 'City',
};
const when = (iso: string) => new Date(iso).toLocaleString('en-IN', { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' });
const waiting = (iso: string) => {
  const h = Math.floor((Date.now() - new Date(iso).getTime()) / 3600000);
  return h < 1 ? 'under an hour' : h < 48 ? `${h} ${h === 1 ? 'hour' : 'hours'}` : `${Math.floor(h / 24)} days`;
};
/** Only http(s) links from the public are made clickable. */
const safeUrl = (v: string) => { try { const u = new URL(v); return u.protocol === 'https:' || u.protocol === 'http:' ? u.toString() : null; } catch { return null; } };

function Stat({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <Card padding="sm">
      <p className="text-xs font-medium text-gray-500">{label}</p>
      <p className="mt-1 text-2xl font-bold text-gray-900">{value}</p>
      {sub && <p className="mt-0.5 text-xs text-gray-500">{sub}</p>}
    </Card>
  );
}

function ResolveModal({ row, onClose, onSave }: { row: { ref: string; name: string }; onClose: () => void; onSave: (note: string) => Promise<void> }) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={`Resolve ${row.ref}`} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={busy || note.trim().length < 3} onClick={async () => { setBusy(true); await onSave(note.trim()); setBusy(false); }}>{busy ? 'Saving…' : 'Mark as resolved'}</Button>
      </>}>
      <label className={labelClass} htmlFor="tk-res">How was {row.name}'s enquiry resolved?</label>
      <textarea id="tk-res" className={`${inputClass} min-h-[110px]`} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Replied by email with a replacement code." />
      <p className="mt-2 text-xs text-gray-500">Kept with the enquiry for your team. Nothing is sent to the person from here; reply to them by email first.</p>
    </Modal>
  );
}

function TicketModal({ id, onClose, onChanged, onResolve, onError }: {
  id: string; onClose: () => void; onChanged: () => void; onResolve: (t: TicketDetail) => void; onError: (m: string) => void;
}) {
  const [t, setT] = useState<TicketDetail | null>(null);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try { setT(await fetchTicket(id)); }
    catch (e) { onError((e as Error).message); onClose(); }
  }, [id, onClose, onError]);
  useEffect(() => { load(); }, [load]);

  const act = async (work: () => Promise<void>) => {
    setBusy(true);
    try { await work(); await load(); onChanged(); }
    catch (e) { onError((e as Error).message); }
    setBusy(false);
  };

  const reply = t ? `mailto:${encodeURIComponent(t.email).replace('%40', '@')}?subject=${encodeURIComponent(`Your BenefitX enquiry ${t.ref}`)}&body=${encodeURIComponent(`Hi ${t.name.split(' ')[0]},\n\n\n\nReference: ${t.ref}`)}` : '#';
  const extra = t ? Object.entries(t.details).filter(([, v]) => typeof v === 'string' && v) : [];

  return (
    <Modal title={t ? `${t.ref} · ${KIND[t.kind].label}` : 'Enquiry'} onClose={onClose} wide
      footer={t ? <>
        <a href={reply} className="mr-auto inline-flex items-center gap-1.5 rounded-lg border border-gray-300 px-3 py-2 text-sm font-medium text-gray-700 hover:bg-gray-50"><Mail className="h-4 w-4" />Reply by email</a>
        {t.status === 'open' && <Button variant="secondary" disabled={busy} onClick={() => act(() => setTicketStatus(t.id, 'in_progress'))}>Mark in progress</Button>}
        {(t.status === 'resolved' || t.status === 'spam') && <Button variant="secondary" disabled={busy} onClick={() => act(() => setTicketStatus(t.id, 'open'))}>Reopen</Button>}
        {(t.status === 'open' || t.status === 'in_progress') && <Button disabled={busy} onClick={() => onResolve(t)}>Resolve…</Button>}
      </> : undefined}>
      {!t ? <p className="text-sm text-gray-500">Loading…</p> : (
        <div className="space-y-4">
          <div>
            <p className="text-base font-semibold text-gray-900">{t.name}{t.company ? ` · ${t.company}` : ''}</p>
            <div className="mt-1 flex flex-wrap gap-1">
              <Chip tone={STATUS[t.status].tone}>{STATUS[t.status].label}</Chip>
              <Chip tone={KIND[t.kind].tone}>{KIND[t.kind].label}</Chip>
              {t.topic && <Chip>{t.topic}</Chip>}
              <Chip>{t.email}</Chip>
              {t.phone && <Chip>{t.phone}</Chip>}
              {t.verified && <Chip tone="green">Verified employee{t.verified_employer ? ` · ${t.verified_employer}` : ''}</Chip>}
              {t.others > 0 && <Chip tone="amber">{n(t.others)} other {t.others === 1 ? 'enquiry' : 'enquiries'} from this email</Chip>}
              <Chip>Received {when(t.created_at)}</Chip>
            </div>
          </div>
          {extra.length > 0 && (
            <dl className="grid gap-x-6 gap-y-1 rounded-lg bg-gray-50 px-3 py-2 text-sm sm:grid-cols-2">
              {extra.map(([k, v]) => {
                const url = safeUrl(v);
                return (
                  <div key={k} className="flex gap-2">
                    <dt className="shrink-0 text-gray-500">{DETAIL_LABEL[k] ?? k}:</dt>
                    <dd className="min-w-0 break-words text-gray-900">{url ? <a className="text-blue-600 hover:underline" href={url} target="_blank" rel="noopener noreferrer nofollow">{v}</a> : v}</dd>
                  </div>
                );
              })}
            </dl>
          )}
          <div>
            <p className={labelClass}>Message</p>
            <p className="whitespace-pre-wrap break-words rounded-lg border border-gray-200 px-3 py-2 text-sm text-gray-900">{t.message}</p>
            <p className="mt-1 text-xs text-gray-500">Written by a member of the public. Treat links with care.</p>
          </div>
          {t.status === 'resolved' && t.resolution && (
            <div className="rounded-lg bg-green-50 px-3 py-2 text-sm text-green-900"><b>Resolved{t.resolved_at ? ` ${when(t.resolved_at)}` : ''}:</b> {t.resolution}</div>
          )}
          <div>
            <p className={labelClass}>Team notes and history</p>
            {t.notes.length === 0 ? <p className="text-sm text-gray-500">No notes yet.</p> : (
              <ul className="space-y-2">
                {t.notes.map((x) => (
                  <li key={x.id} className={`rounded-lg px-3 py-2 text-sm ${x.kind === 'status' ? 'bg-gray-50 text-gray-600' : 'bg-blue-50 text-gray-900'}`}>
                    <p className="whitespace-pre-wrap break-words">{x.body}</p>
                    <p className="mt-0.5 text-xs text-gray-500">{x.author ?? 'Admin'} · {when(x.created_at)}</p>
                  </li>
                ))}
              </ul>
            )}
            <div className="mt-3 flex gap-2">
              <input className={inputClass} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Add a note for your team (not sent to the person)" aria-label="Add a team note" />
              <Button variant="secondary" disabled={busy || !note.trim()} onClick={() => act(async () => { await addTicketNote(t.id, note.trim()); setNote(''); })}>Add note</Button>
            </div>
          </div>
        </div>
      )}
    </Modal>
  );
}

const STATUS_TABS: { key: string; label: string }[] = [
  { key: 'active', label: 'To do' }, { key: 'open', label: 'New' }, { key: 'in_progress', label: 'In progress' },
  { key: 'resolved', label: 'Resolved' }, { key: 'spam', label: 'Spam' }, { key: '', label: 'All' },
];

export function BenefitxEnquiries() {
  const [data, setData] = useState<TicketInbox | null>(null);
  const [status, setStatus] = useState('active');
  const [kind, setKind] = useState<TicketKind | ''>('');
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const [resolve, setResolve] = useState<{ id: string; ref: string; name: string } | null>(null);
  const [bump, setBump] = useState(0);

  const load = useCallback(async () => {
    try { setData(await fetchTickets(status || null, kind || null, query)); }
    catch (e) { setError((e as Error).message); }
  }, [status, kind, query]);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<unknown>) => {
    setError('');
    setSuccess('');
    try { await work(); await load(); setBump((b) => b + 1); setSuccess(done); return true; }
    catch (e) { setError((e as Error).message); return false; }
  };

  const actions = (r: TicketRow) => [
    { label: 'Open…', onSelect: () => setOpen(r.id) },
    ...(r.status === 'open' ? [{ label: 'Mark in progress', onSelect: () => run(`${r.ref} is in progress.`, () => setTicketStatus(r.id, 'in_progress')) }] : []),
    ...(r.status === 'open' || r.status === 'in_progress' ? [
      { label: 'Resolve…', onSelect: () => setResolve({ id: r.id, ref: r.ref, name: r.name }) },
      { label: 'Mark as spam', danger: true, onSelect: () => run(`${r.ref} marked as spam.`, () => setTicketStatus(r.id, 'spam')) },
    ] : [{ label: 'Reopen', onSelect: () => run(`${r.ref} reopened.`, () => setTicketStatus(r.id, 'open')) }]),
  ];

  const c = data?.counts;
  const pill = (on: boolean) => `rounded-full px-3 py-1 text-xs font-medium ${on ? 'bg-gray-900 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`;

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Enquiries"
        subtitle="Customer questions, partnership enquiries and creator or affiliate applications sent from the website. Reply by email, then resolve here."
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      {!data || !c ? (!error && <p className="text-sm text-gray-500">Loading…</p>) : (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label="New" value={n(c.open)} sub={c.oldest_open ? `Oldest has waited ${waiting(c.oldest_open)}` : 'Nothing waiting'} />
            <Stat label="In progress" value={n(c.in_progress)} />
            <Stat label="Resolved" value={n(c.resolved)} sub={c.spam ? `${n(c.spam)} marked as spam` : undefined} />
            <Stat label="To do by type" value={n(c.support + c.partnership + c.creator)} sub={`${n(c.support)} customer · ${n(c.partnership)} partnership · ${n(c.creator)} creator`} />
          </div>

          <Card padding="none" className="mt-5">
            <div className="flex flex-wrap items-center gap-2 border-b border-gray-100 px-4 py-3">
              <div className="flex flex-wrap gap-1.5" role="group" aria-label="Status">
                {STATUS_TABS.map((s) => <button key={s.key} type="button" className={pill(status === s.key)} aria-pressed={status === s.key} onClick={() => setStatus(s.key)}>{s.label}</button>)}
              </div>
              <select className={`${inputClass} !w-auto`} aria-label="Type" value={kind} onChange={(e) => setKind(e.target.value as TicketKind | '')}>
                <option value="">All types</option>
                <option value="support">Customer questions</option>
                <option value="partnership">Partnerships</option>
                <option value="creator">Creators and affiliates</option>
                <option value="employer">HR requests</option>
                <option value="placement">Feature requests</option>
              </select>
              <form className="ml-auto flex gap-2" onSubmit={(e) => { e.preventDefault(); setQuery(search.trim()); }}>
                <input className={`${inputClass} !w-56`} value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Reference, name, email or text" aria-label="Search enquiries" />
                <Button variant="secondary" size="sm" type="submit">Search</Button>
              </form>
            </div>
            {data.rows.length === 0 ? (
              <EmptyState title="Nothing here" body={query ? 'No enquiry matches that search.' : 'Enquiries sent from the Contact, Partner with us and Creators pages appear here.'} />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>From</th>
                      <th className={thClass}>Enquiry</th>
                      <th className={thClass}>Received</th>
                      <th className={thClass}><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.rows.map((r) => (
                      <tr key={r.id}>
                        <td className={`${tdClass} min-w-[14rem]`}>
                          <button type="button" className="text-left font-medium text-gray-900 hover:underline" onClick={() => setOpen(r.id)}>{r.name}</button>
                          <p className="text-xs text-gray-500">{r.email}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            <Chip tone={STATUS[r.status].tone}>{STATUS[r.status].label}</Chip>
                            <Chip tone={KIND[r.kind].tone}>{KIND[r.kind].label}</Chip>
                            {r.company && <Chip>{r.company}</Chip>}
                            {r.verified && <Chip tone="green">Verified employee</Chip>}
                          </div>
                        </td>
                        <td className={`${tdClass} min-w-[18rem] max-w-md`}>
                          <p className="break-words text-gray-700">{r.excerpt}{r.excerpt.length >= 160 ? '…' : ''}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            <Chip>{r.ref}</Chip>
                            {r.topic && <Chip>{r.topic}</Chip>}
                            {r.notes > 0 && <Chip tone="blue">{n(r.notes)} {r.notes === 1 ? 'note' : 'notes'}</Chip>}
                          </div>
                        </td>
                        <td className={tdClass}>{formatDate(r.created_at)}</td>
                        <td className={`${tdClass} text-right`}><Kebab label={`Actions for ${r.ref}`} items={actions(r)} /></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Card>
        </>
      )}

      {open && <TicketModal key={`${open}-${bump}`} id={open} onClose={() => setOpen(null)} onChanged={load} onError={setError}
        onResolve={(t) => setResolve({ id: t.id, ref: t.ref, name: t.name })} />}
      {resolve && <ResolveModal row={resolve} onClose={() => setResolve(null)}
        onSave={async (note) => { if (await run(`${resolve.ref} resolved.`, () => setTicketStatus(resolve.id, 'resolved', note))) setResolve(null); }} />}
    </BenefitxLayout>
  );
}
