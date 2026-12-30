import { ReactNode, useCallback, useEffect, useState } from 'react';
import { Check, Copy, ExternalLink, Plus } from 'lucide-react';
import { Button } from '../../components/ui/Button';
import { Card } from '../../components/ui/Card';
import { DashboardLayout } from '../../components/layouts/DashboardLayout';
import { Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from '../admin/benefitx/ui';
import { employerMenuItems } from './employerMenuItems';
import {
  SITE, addDays, deleteNotice, fetchMe, fetchNotices, fetchReport, fetchRequests, fmtDate, fmtMonth, saveNotice, sendRequest, todayIST,
  type HrMe, type HrReport, type HrRequest, type Notice as Ann, type NoticeInput,
} from './hrApi';

const CATEGORY: Record<string, string> = { shopping: 'Shopping', travel: 'Travel', food: 'Food', electronics: 'Electronics', health: 'Health', finance: 'Finance', other: 'Other' };
const num = (n: number | null) => (n === null ? 'Fewer than 3' : n.toLocaleString('en-IN'));

/** Page frame shared by every HR screen: loads the company once and shows its name. */
function Shell({ title, subtitle, actions, children }: { title: string; subtitle: string; actions?: ReactNode; children: (me: HrMe) => ReactNode }) {
  const [me, setMe] = useState<HrMe | null>(null);
  const [error, setError] = useState('');
  useEffect(() => { fetchMe().then(setMe).catch((e) => setError((e as Error).message)); }, []);
  return (
    <DashboardLayout menuItems={employerMenuItems} title="BenefitX for HR">
      <div className="mb-5 flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="text-[11px] font-bold uppercase tracking-widest text-blue-600">BenefitX{me ? ` · ${me.name}` : ''}</p>
          <h2 className="text-2xl font-bold text-gray-900">{title}</h2>
          <p className="mt-0.5 text-sm text-gray-500">{subtitle}</p>
        </div>
        {actions && me && <div className="flex flex-shrink-0 items-center gap-2">{actions}</div>}
      </div>
      {error && <Notice kind="error">{error}</Notice>}
      {!me && !error && <p className="py-10 text-center text-sm text-gray-500">Loading…</p>}
      {me && children(me)}
    </DashboardLayout>
  );
}

function Stat({ k, v, h }: { k: string; v: string; h?: string }) {
  return <Card><p className="text-xs text-gray-500">{k}</p><p className="mt-1 text-xl font-bold text-gray-900">{v}</p>{h && <p className="mt-0.5 text-xs text-gray-500">{h}</p>}</Card>;
}

// ---------------------------------------------------------------- Usage
export function EmployerUsage() {
  return (
    <Shell title="Usage" subtitle="How your staff use BenefitX. Totals only: BenefitX never shows which employee unlocked what, and any number below 3 is hidden.">
      {(me) => <UsageBody me={me} />}
    </Shell>
  );
}

function UsageBody({ me }: { me: HrMe }) {
  const [months, setMonths] = useState(6);
  const [r, setR] = useState<HrReport | null>(null);
  const [error, setError] = useState('');
  useEffect(() => { setR(null); fetchReport(months).then(setR).catch((e) => setError((e as Error).message)); }, [months]);
  if (error) return <Notice kind="error">{error}</Notice>;
  if (!r) return <p className="py-10 text-center text-sm text-gray-500">Loading…</p>;
  const max = Math.max(1, ...r.by_month.map((m) => Math.max(m.verified ?? 0, m.unlocked ?? 0)));
  return (
    <>
      <div className="mb-3 flex items-center gap-2">
        <span className="text-xs font-semibold text-gray-600">Period</span>
        {[3, 6, 12].map((m) => (
          <button key={m} type="button" aria-pressed={months === m} onClick={() => setMonths(m)}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold ${months === m ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            Last {m} months
          </button>
        ))}
        <span className="text-xs text-gray-500">since {fmtDate(r.since)}</span>
      </div>
      <div className="mb-4 grid grid-cols-2 gap-3 md:grid-cols-5">
        <Stat k="Staff verified" v={num(r.staff_verified)} h={`${num(r.new_verified)} new in this period`} />
        <Stat k="Staff who unlocked an offer" v={num(r.staff_who_claimed)} h="In this period" />
        <Stat k="Offers unlocked" v={num(r.offers_unlocked)} h="In this period" />
        <Stat k="Marked as used" v={num(r.marked_used)} h="Told us they used the code" />
        <Stat k="Offers open to your staff" v={r.offers_available.toLocaleString('en-IN')} h="Live right now" />
      </div>

      <h3 className="mb-2 mt-6 text-sm font-bold text-gray-900">Month by month</h3>
      <Card>
        <div className="space-y-2" role="table" aria-label="Staff verified and offers unlocked by month">
          {r.by_month.map((m) => (
            <div key={m.month} role="row" className="grid grid-cols-[80px_1fr] items-center gap-3 text-xs">
              <span role="rowheader" className="font-semibold text-gray-700">{fmtMonth(m.month)}</span>
              <div className="space-y-1">
                {([['verified', 'Verified', 'bg-blue-600'], ['unlocked', 'Unlocked', 'bg-teal-500']] as const).map(([key, label, color]) => (
                  <div key={key} role="cell" className="flex items-center gap-2">
                    <div className="h-2.5 rounded-full bg-gray-100" style={{ width: '100%', maxWidth: 420 }}>
                      <div className={`h-2.5 rounded-full ${color}`} style={{ width: `${((m[key] ?? 0) / max) * 100}%` }} />
                    </div>
                    <span className="w-40 flex-none text-gray-600">{label}: {m[key] === null ? 'fewer than 3' : m[key]}</span>
                  </div>
                ))}
              </div>
            </div>
          ))}
        </div>
      </Card>

      <div className="mt-6 grid gap-4 md:grid-cols-2">
        {([['Most-used brands', r.top_brands.map((b) => [b.name, b.unlocked])], ['Most-used categories', r.top_categories.map((c) => [CATEGORY[c.category] || c.category, c.unlocked])]] as const).map(([title, rows]) => (
          <div key={title}>
            <h3 className="mb-2 text-sm font-bold text-gray-900">{title}</h3>
            <Card padding="none">
              {rows.length === 0 ? <p className="px-5 py-6 text-sm text-gray-500">Shown once at least 3 offers have been unlocked in one {title.includes('brand') ? 'brand' : 'category'}.</p> : (
                <ul className="divide-y divide-gray-100">
                  {rows.map(([n, v]) => <li key={n} className="flex justify-between px-5 py-2.5 text-sm"><span className="text-gray-800">{n}</span><span className="font-semibold text-gray-900">{v} unlocked</span></li>)}
                </ul>
              )}
            </Card>
          </div>
        ))}
      </div>
      <p className="mt-4 text-xs text-gray-500">Staff of {me.name} are people who verified an email on {me.domains.map((d) => `@${d}`).join(', ')}.</p>
    </>
  );
}

// ---------------------------------------------------------------- Invite staff
function CopyBox({ label, text, rows = 1 }: { label: string; text: string; rows?: number }) {
  const [done, setDone] = useState(false);
  const copy = async () => { try { await navigator.clipboard.writeText(text); setDone(true); setTimeout(() => setDone(false), 2000); } catch { /* clipboard blocked */ } };
  return (
    <div>
      <p className={labelClass}>{label}</p>
      <div className="flex items-start gap-2">
        {rows > 1
          ? <textarea readOnly className={`${inputClass} min-h-[150px] font-normal`} value={text} aria-label={label} />
          : <input readOnly className={inputClass} value={text} aria-label={label} />}
        <Button size="sm" variant="secondary" onClick={copy}>{done ? <><Check className="mr-1 h-4 w-4" />Copied</> : <><Copy className="mr-1 h-4 w-4" />Copy</>}</Button>
      </div>
    </div>
  );
}

export function EmployerInvite() {
  return (
    <Shell title="Invite staff" subtitle="Share this with your team on Slack, Teams or email. Staff verify their own work email; you don't upload any employee list.">
      {(me) => {
        const page = `${SITE}/corporate/${me.slug}`;
        const msg = `Hi team,\n\nWe've joined BenefitX, which gives ${me.name} employees exclusive offers and gift card savings at brands we all use.\n\nTo get started, open ${page} and verify your work email (${me.domains.map((d) => `@${d}`).join(' or ')}). It takes a minute and your codes stay private to you.\n\nThanks!`;
        return (
          <div className="grid gap-4 lg:grid-cols-[1fr_320px]">
            <Card>
              <div className="space-y-5">
                <CopyBox label="Your company's page on BenefitX" text={page} />
                <CopyBox label="Message to share" text={msg} rows={8} />
                <a className="inline-flex items-center gap-1 text-sm font-medium text-blue-700 hover:underline" href={page} target="_blank" rel="noopener noreferrer">Open the page <ExternalLink className="h-3.5 w-3.5" /></a>
              </div>
            </Card>
            <Card>
              <h3 className="text-sm font-bold text-gray-900">Who can join</h3>
              <p className="mt-1 text-sm text-gray-600">Anyone with a work email on:</p>
              <div className="mt-2 flex flex-wrap gap-1">{me.domains.map((d) => <Chip key={d}>@{d}</Chip>)}</div>
              <p className="mt-3 text-xs text-gray-500">Need another domain added, for example after a merger? Use Request brands → Something else.</p>
              <h3 className="mt-5 text-sm font-bold text-gray-900">HR people with access</h3>
              <ul className="mt-1 space-y-1 text-sm text-gray-700">{me.colleagues.map((c) => <li key={c}>{c}</li>)}</ul>
            </Card>
          </div>
        );
      }}
    </Shell>
  );
}

// ---------------------------------------------------------------- Announcements
export function EmployerAnnouncements() {
  const [edit, setEdit] = useState<Ann | 'new' | null>(null);
  return (
    <Shell title="Announcements" subtitle="Short notes your verified staff see at the top of My offers on BenefitX, between the dates you choose. Up to 5 show at once."
      actions={<Button size="sm" onClick={() => setEdit('new')}><Plus className="mr-1.5 h-4 w-4" />New announcement</Button>}>
      {() => <AnnouncementsBody edit={edit} setEdit={setEdit} />}
    </Shell>
  );
}

function AnnouncementsBody({ edit, setEdit }: { edit: Ann | 'new' | null; setEdit: (e: Ann | 'new' | null) => void }) {
  const [rows, setRows] = useState<Ann[] | null>(null);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const today = todayIST();
  const load = useCallback(() => fetchNotices().then(setRows).catch((e) => setError((e as Error).message)), []);
  useEffect(() => { load(); }, [load]);
  const run = async (done: string, work: () => Promise<unknown>) => {
    setError(''); setSuccess('');
    try { await work(); await load(); setSuccess(done); } catch (e) { setError((e as Error).message); }
  };
  const state = (n: Ann) => (!n.is_live ? ['gray', 'Draft'] : today < n.starts_on ? ['amber', 'Scheduled'] : today > n.ends_on ? ['gray', 'Ended'] : ['green', 'Showing']) as ['gray' | 'amber' | 'green', string];
  return (
    <>
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      <Card padding="none">
        {!rows ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : rows.length === 0 ? (
          <EmptyState title="No announcements yet" body="Tell staff about a new offer, a gift card for Diwali, or how to use BenefitX." action={<Button size="sm" onClick={() => setEdit('new')}><Plus className="mr-1.5 h-4 w-4" />New announcement</Button>} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Announcement</th><th className={thClass}>Dates</th><th className={thClass}>Status</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {rows.map((n) => {
                  const [tone, label] = state(n);
                  return (
                    <tr key={n.id}>
                      <td className={tdClass}><p className="font-semibold text-gray-900">{n.title}</p><p className="max-w-md truncate text-xs text-gray-500">{n.body}</p></td>
                      <td className={tdClass}>{fmtDate(n.starts_on)} – {fmtDate(n.ends_on)}</td>
                      <td className={tdClass}><Chip tone={tone}>{label}</Chip></td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab label={`Actions for ${n.title}`} items={[
                          { label: 'Edit…', onSelect: () => setEdit(n) },
                          { label: n.is_live ? 'Turn off' : 'Turn on', onSelect: () => run(`"${n.title}" is now ${n.is_live ? 'off' : 'on'}.`, () => saveNotice({ ...n, link_url: n.link_url || '', is_live: !n.is_live })) },
                          { label: 'Delete', danger: true, onSelect: () => { if (window.confirm(`Delete "${n.title}"?`)) run('Announcement deleted.', () => deleteNotice(n.id)); } },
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
      {edit && <NoticeModal n={edit === 'new' ? null : edit} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); run('Announcement saved.', async () => {}); }} />}
    </>
  );
}

function NoticeModal({ n, onClose, onSaved }: { n: Ann | null; onClose: () => void; onSaved: () => void }) {
  const today = todayIST();
  const [v, setV] = useState<NoticeInput>(n ? { ...n, link_url: n.link_url || '' } : { id: null, title: '', body: '', link_url: '', starts_on: today, ends_on: addDays(today, 14), is_live: true });
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const set = (k: keyof NoticeInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value });
  const save = async () => {
    setErr('');
    if (v.title.trim().length < 3) return setErr('Add a title of at least 3 characters.');
    if (v.body.trim().length < 10) return setErr('Write at least 10 characters.');
    if (v.link_url && !/^https:\/\/[a-z0-9.-]+\.[a-z]{2,}(\/[^\s"'<>]*)?$/.test(v.link_url.trim())) return setErr('The link must start with https://');
    if (v.ends_on < v.starts_on) return setErr('The end date must be on or after the start date.');
    if (v.ends_on > addDays(v.starts_on, 90)) return setErr('An announcement can run for up to 90 days.');
    setBusy(true);
    try { await saveNotice(v); onSaved(); } catch (e) { setErr((e as Error).message); setBusy(false); }
  };
  return (
    <Modal title={n ? 'Edit announcement' : 'New announcement'} onClose={onClose}
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} disabled={busy}>{busy ? 'Saving…' : 'Save'}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      <div className="space-y-4">
        <div><label className={labelClass} htmlFor="an-title">Title</label><input id="an-title" className={inputClass} maxLength={80} value={v.title} onChange={set('title')} placeholder="e.g. New: 20% off at your favourite cafe" /></div>
        <div>
          <label className={labelClass} htmlFor="an-body">Message <span className="font-normal text-gray-400">(plain text, up to 600 characters)</span></label>
          <textarea id="an-body" className={`${inputClass} min-h-[110px]`} maxLength={600} value={v.body} onChange={set('body')} />
          <p className="mt-1 text-right text-xs text-gray-400">{v.body.length}/600</p>
        </div>
        <div><label className={labelClass} htmlFor="an-link">Link <span className="font-normal text-gray-400">(optional)</span></label><input id="an-link" className={inputClass} value={v.link_url} onChange={set('link_url')} placeholder="https://" inputMode="url" /></div>
        <div className="grid grid-cols-2 gap-3">
          <div><label className={labelClass} htmlFor="an-start">Show from</label><input id="an-start" type="date" className={inputClass} value={v.starts_on} onChange={set('starts_on')} /></div>
          <div><label className={labelClass} htmlFor="an-end">Until</label><input id="an-end" type="date" className={inputClass} value={v.ends_on} onChange={set('ends_on')} /></div>
        </div>
        <label className="flex items-center gap-2 text-sm text-gray-700"><input type="checkbox" checked={v.is_live} onChange={(e) => setV({ ...v, is_live: e.target.checked })} />Show to staff on these dates</label>
      </div>
    </Modal>
  );
}

// ---------------------------------------------------------------- Request brands
const REQ_STATUS: Record<HrRequest['status'], [string, 'amber' | 'blue' | 'green' | 'gray']> = {
  open: ['Received', 'amber'], in_progress: ['Working on it', 'blue'], resolved: ['Done', 'green'], spam: ['Closed', 'gray'],
};

export function EmployerRequests() {
  return (
    <Shell title="Request brands" subtitle="Tell the BenefitX team which brands or kinds of offers your staff want. You'll see the reply here.">
      {() => <RequestsBody />}
    </Shell>
  );
}

function RequestsBody() {
  const [rows, setRows] = useState<HrRequest[] | null>(null);
  const [topic, setTopic] = useState('A brand');
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const load = useCallback(() => fetchRequests().then(setRows).catch((e) => setError((e as Error).message)), []);
  useEffect(() => { load(); }, [load]);
  const send = async () => {
    setError(''); setSuccess('');
    if (msg.trim().length < 10) return setError('Write at least 10 characters.');
    setBusy(true);
    try { const r = await sendRequest(topic, msg); setMsg(''); setSuccess(`Sent. Reference ${r.ref}.`); await load(); }
    catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  };
  return (
    <div className="grid gap-4 lg:grid-cols-[380px_1fr]">
      <Card>
        {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
        {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
        <div className="space-y-4">
          <div>
            <label className={labelClass} htmlFor="rq-topic">What are you asking for?</label>
            <select id="rq-topic" className={inputClass} value={topic} onChange={(e) => setTopic(e.target.value)}>
              <option>A brand</option><option>A category</option><option>Something else</option>
            </select>
          </div>
          <div>
            <label className={labelClass} htmlFor="rq-msg">Details</label>
            <textarea id="rq-msg" className={`${inputClass} min-h-[130px]`} maxLength={2000} value={msg} onChange={(e) => setMsg(e.target.value)}
              placeholder={topic === 'A brand' ? 'e.g. Our team orders a lot from … Could you get an offer from them?' : topic === 'A category' ? 'e.g. More fitness and gym offers' : 'Tell us what you need'} />
          </div>
          <Button size="sm" onClick={send} disabled={busy}>{busy ? 'Sending…' : 'Send request'}</Button>
        </div>
      </Card>
      <div>
        <h3 className="mb-2 text-sm font-bold text-gray-900">Your company's requests</h3>
        <Card padding="none">
          {!rows ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : rows.length === 0 ? (
            <p className="px-5 py-8 text-center text-sm text-gray-500">No requests yet.</p>
          ) : (
            <ul className="divide-y divide-gray-100">
              {rows.map((r) => (
                <li key={r.ref} className="px-5 py-3">
                  <div className="flex flex-wrap items-center gap-2">
                    <Chip tone={REQ_STATUS[r.status][1]}>{REQ_STATUS[r.status][0]}</Chip>
                    <span className="text-xs text-gray-500">{r.ref} · {r.topic.replace(/^HR request: /, '')} · {fmtDate(r.created_at)} · {r.by}</span>
                  </div>
                  <p className="mt-1 whitespace-pre-line text-sm text-gray-800">{r.message}</p>
                  {r.resolution && <p className="mt-2 rounded-lg bg-green-50 px-3 py-2 text-sm text-gray-800"><b>BenefitX:</b> {r.resolution}</p>}
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>
    </div>
  );
}
