import { useCallback, useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { DashboardLayout } from '../../components/layouts/DashboardLayout';
import { Button } from '../../components/ui/Button';
import { Card } from '../../components/ui/Card';
import { supabase } from '../../lib/supabase';
import { CATEGORIES, CATEGORY_LABEL, formatDate, type Category } from '../admin/benefitx/benefitxApi';
import { Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from '../admin/benefitx/ui';
import { brandMenuItems } from '../brand/brandMenuItems';
import { clientMenuItems } from './clientMenuItems';
import { BenefitxReport } from './BenefitxReport';

// The benefitx_* functions are newer than the generated database types.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

type Status = 'submitted' | 'approved' | 'live' | 'paused' | 'rejected';
type Audience = 'all_verified' | 'selected_employers' | 'students';
interface StoreListing {
  id: string; status: Status; source: 'admin' | 'store' | 'brand'; audience: Audience | 'public'; employer_ids: string[];
  category: Category; public_comparison: string | null; review_note: string | null; verified_on: string | null;
  went_live_at: string | null; submitted_at: string; claims: number; claims_30d: number;
}
interface StoreOffer {
  offer_id: string; title: string; coupon_type: 'unique' | 'generic' | null; status: string | null; valid_until: string | null;
  codes_left: number | null; problem: string | null; listing: StoreListing | null;
}
type Kind = 'store' | 'brand';
interface Overview { name: string | null; approved: boolean; employers: { id: string; name: string }[]; offers: StoreOffer[] }

const STATUS: Record<Status, { label: string; tone: 'amber' | 'blue' | 'green' | 'gray' | 'red'; help: string }> = {
  submitted: { label: 'Waiting for review', tone: 'amber', help: 'The BenefitX team is reviewing it.' },
  approved: { label: 'Approved, not live yet', tone: 'blue', help: 'Approved. It goes live once it has been checked.' },
  live: { label: 'Live on BenefitX', tone: 'green', help: 'Verified employees can claim it.' },
  paused: { label: 'Taken down', tone: 'gray', help: 'Not shown on BenefitX. People who already claimed keep their codes.' },
  rejected: { label: 'Not accepted', tone: 'red', help: 'See the reason, change it and send it again.' },
};
const n = (v: number | null | undefined) => (v ?? 0).toLocaleString('en-IN');

async function call<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw new Error(error.message || 'Something went wrong');
  return data as T;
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

function SubmitModal({ offer, employers, onClose, onSave }: {
  offer: StoreOffer; employers: Overview['employers']; onClose: () => void;
  onSave: (v: { category: Category; audience: Audience; employers: string[]; comparison: string }) => Promise<void>;
}) {
  const l = offer.listing;
  const [category, setCategory] = useState<Category>(l?.category ?? 'shopping');
  const [audience, setAudience] = useState<Audience>(l?.audience === 'selected_employers' || l?.audience === 'students' ? l.audience : 'all_verified');
  const [picked, setPicked] = useState<string[]>(l?.employer_ids ?? []);
  const [comparison, setComparison] = useState(l?.public_comparison ?? '');
  const [busy, setBusy] = useState(false);
  const valid = audience !== 'selected_employers' || picked.length > 0;
  const toggle = (id: string) => setPicked((p) => (p.includes(id) ? p.filter((x) => x !== id) : [...p, id]));

  return (
    <Modal title={l ? `Change submission: ${offer.title}` : `Send to BenefitX: ${offer.title}`} onClose={onClose} wide
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={!valid || busy} onClick={async () => { setBusy(true); await onSave({ category, audience, employers: audience === 'selected_employers' ? picked : [], comparison: comparison.trim() }); setBusy(false); }}>
          {busy ? 'Sending…' : l?.status === 'rejected' ? 'Send again for review' : l ? 'Save changes' : 'Send for review'}
        </Button>
      </>}>
      <div className="space-y-4">
        {l?.status === 'rejected' && l.review_note && (
          <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-800"><b>Why it was not accepted:</b> {l.review_note}</p>
        )}
        <div>
          <label className={labelClass} htmlFor="bx-cat">Category</label>
          <select id="bx-cat" className={inputClass} value={category} onChange={(e) => setCategory(e.target.value as Category)}>
            {CATEGORIES.map((c) => <option key={c} value={c}>{CATEGORY_LABEL[c]}</option>)}
          </select>
        </div>
        <div>
          <span className={labelClass}>Who can claim it</span>
          <div className="space-y-2 text-sm text-gray-700">
            <label className="flex items-start gap-2"><input type="radio" className="mt-1" name="bx-aud" checked={audience === 'all_verified'} onChange={() => setAudience('all_verified')} /><span><b>Every verified employee</b><br /><span className="text-xs text-gray-500">Anyone who has proved a work email on BenefitX.</span></span></label>
            <label className="flex items-start gap-2"><input type="radio" className="mt-1" name="bx-aud" checked={audience === 'students'} onChange={() => setAudience('students')} /><span><b>Verified students</b><br /><span className="text-xs text-gray-500">Anyone who has proved a college email (for example ending .ac.in or .edu.in). Employees cannot claim it.</span></span></label>
            <label className="flex items-start gap-2"><input type="radio" className="mt-1" name="bx-aud" checked={audience === 'selected_employers'} onChange={() => setAudience('selected_employers')} disabled={employers.length === 0} /><span><b>Employees of selected companies only</b><br /><span className="text-xs text-gray-500">{employers.length === 0 ? 'No companies are set up on BenefitX yet.' : 'Use this for a stronger offer you do not want everyone to have.'}</span></span></label>
          </div>
        </div>
        {audience === 'selected_employers' && (
          <div>
            <span className={labelClass}>Companies ({picked.length} selected)</span>
            <div className="grid max-h-48 gap-1 overflow-y-auto rounded-lg border border-gray-200 p-2 sm:grid-cols-2">
              {employers.map((e) => (
                <label key={e.id} className="flex items-center gap-2 rounded px-2 py-1 text-sm text-gray-700 hover:bg-gray-50">
                  <input type="checkbox" checked={picked.includes(e.id)} onChange={() => toggle(e.id)} />{e.name}
                </label>
              ))}
            </div>
          </div>
        )}
        <div>
          <label className={labelClass} htmlFor="bx-cmp">Your best public offer right now (optional)</label>
          <input id="bx-cmp" className={inputClass} maxLength={160} value={comparison} onChange={(e) => setComparison(e.target.value)} placeholder="e.g. 10% off for new customers on the website" />
          <p className="mt-1 text-xs text-gray-500">Shown next to the employee offer so people can see it is better. Be accurate: the BenefitX agent compares it with your site.</p>
        </div>
        <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-800">The BenefitX team reviews every offer before it goes live. Codes are given one per verified person and are never shown on a public page.</p>
      </div>
    </Modal>
  );
}

interface CodesResult { added: number; already_there: number; not_valid: number; repeated: number; codes_left: number }
const CODE_OK = /^[A-Za-z0-9][A-Za-z0-9_-]{2,63}$/;

function CodesModal({ offer, onClose, onSave }: { offer: StoreOffer; onClose: () => void; onSave: (codes: string[], expires: string | null) => Promise<void> }) {
  const [text, setText] = useState('');
  const [expires, setExpires] = useState('');
  const [busy, setBusy] = useState(false);
  const lines = useMemo(() => text.split(/[\s,;]+/).map((c) => c.trim()).filter(Boolean), [text]);
  const good = useMemo(() => Array.from(new Set(lines.filter((c) => CODE_OK.test(c)))), [lines]);
  const bad = lines.filter((c) => !CODE_OK.test(c));
  const tooMany = lines.length > 2000;
  const today = new Date().toISOString().slice(0, 10);
  const onFile = async (f: File | undefined) => {
    if (!f) return;
    if (f.size > 200_000) { setText('This file is too large. Add at most 2,000 codes at a time.'); return; }
    setText(await f.text());
  };
  return (
    <Modal title={`Add codes: ${offer.title}`} onClose={onClose} wide
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={busy || good.length === 0 || tooMany || (!!expires && expires <= today)} onClick={async () => { setBusy(true); await onSave(good, expires ? `${expires}T23:59:59+05:30` : null); setBusy(false); }}>
          {busy ? 'Adding…' : `Add ${n(good.length)} ${good.length === 1 ? 'code' : 'codes'}`}
        </Button>
      </>}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="bx-codes">One-time codes</label>
          <textarea id="bx-codes" className={`${inputClass} h-40 font-mono text-xs`} value={text} onChange={(e) => setText(e.target.value)} placeholder={'One code per line, or separated by commas\nSAVE-A1B2C3\nSAVE-D4E5F6'} spellCheck={false} />
          <p className="mt-1 text-xs text-gray-500">Letters, numbers, dash and underscore, 3 to 64 characters. Up to 2,000 at a time. Or choose a text or CSV file with one code per line: <input type="file" accept=".txt,.csv,text/plain,text/csv" className="text-xs" onChange={(e) => onFile(e.target.files?.[0])} /></p>
        </div>
        <div className="flex flex-wrap gap-1">
          <Chip tone={good.length ? 'green' : 'gray'}>{n(good.length)} ready to add</Chip>
          {lines.length - bad.length - good.length > 0 && <Chip>{n(lines.length - bad.length - good.length)} repeated</Chip>}
          {bad.length > 0 && <Chip tone="red" title={bad.slice(0, 5).join(', ')}>{n(bad.length)} not valid, will be skipped</Chip>}
          {tooMany && <Chip tone="red">More than 2,000: split the list</Chip>}
        </div>
        <div>
          <label className={labelClass} htmlFor="bx-codes-exp">Codes stop working on (optional)</label>
          <input id="bx-codes-exp" type="date" className={inputClass} min={today} value={expires} onChange={(e) => setExpires(e.target.value)} />
          {!!expires && expires <= today && <p className="mt-1 text-xs text-red-700">Pick a date after today.</p>}
        </div>
        <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-800">Codes are stored securely and given one per verified person. They are never shown on a public page, and you cannot read them back here, so keep your own copy.</p>
      </div>
    </Modal>
  );
}

function ConfirmModal({ title, body, action, onClose, onConfirm }: { title: string; body: string; action: string; onClose: () => void; onConfirm: () => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={title} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button variant="danger" disabled={busy} onClick={async () => { setBusy(true); await onConfirm(); setBusy(false); }}>{busy ? 'Working…' : action}</Button>
      </>}>
      <p className="text-sm text-gray-700">{body}</p>
    </Modal>
  );
}

function BenefitxPortal({ kind }: { kind: Kind }) {
  const offersPath = kind === 'store' ? '/client/offers' : '/brand/rewards';
  const offersLabel = kind === 'store' ? 'Offers' : 'My Rewards';
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [submitting, setSubmitting] = useState<StoreOffer | null>(null);
  const [removing, setRemoving] = useState<StoreOffer | null>(null);
  const [addingCodes, setAddingCodes] = useState<StoreOffer | null>(null);
  const [featureAsk, setFeatureAsk] = useState<{ id: string; title: string } | null>(null);

  const load = useCallback(async () => {
    try { setData(await call<Overview>(`benefitx_${kind}_overview`)); }
    catch (e) { setError((e as Error).message); }
  }, [kind]);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<unknown>) => {
    setError('');
    setSuccess('');
    try { await work(); await load(); setSuccess(done); return true; }
    catch (e) { setError((e as Error).message); return false; }
  };

  const employerName = useMemo(() => new Map((data?.employers ?? []).map((e) => [e.id, e.name])), [data]);
  const listed = data?.offers.filter((o) => o.listing) ?? [];
  const live = listed.filter((o) => o.listing!.status === 'live').length;
  const waiting = listed.filter((o) => o.listing!.status === 'submitted').length;
  const claims = listed.reduce((s, o) => s + o.listing!.claims, 0);
  const claims30 = listed.reduce((s, o) => s + o.listing!.claims_30d, 0);

  const actions = (o: StoreOffer) => {
    const l = o.listing;
    const codes = o.coupon_type === 'unique' ? [{ label: 'Add codes…', onSelect: () => setAddingCodes(o) }] : [];
    const blocked = !data?.approved ? 'Waiting for brand approval' : o.problem ? 'Fix the offer first' : '';
    if (!l) return [...(blocked ? [] : [{ label: 'Send to BenefitX…', onSelect: () => setSubmitting(o) }]), ...codes];
    if (l.source === kind && l.status === 'submitted') return [{ label: 'Change submission…', onSelect: () => setSubmitting(o) }, ...codes, { label: 'Withdraw…', danger: true, onSelect: () => setRemoving(o) }];
    if (l.source === kind && l.status === 'rejected') return [{ label: 'Change and send again…', onSelect: () => setSubmitting(o) }, ...codes, { label: 'Remove', danger: true, onSelect: () => setRemoving(o) }];
    if (l.status === 'live' || l.status === 'approved') return [...codes, { label: 'Take down…', danger: true, onSelect: () => setRemoving(o) }];
    return codes;
  };

  return (
    <DashboardLayout menuItems={kind === 'store' ? clientMenuItems : brandMenuItems} title="BenefitX">
      <div className="mb-5">
        <p className="text-[11px] font-bold uppercase tracking-widest text-blue-600">BenefitX</p>
        <h1 className="text-2xl font-bold text-gray-900">Offers for verified employees</h1>
        <p className="mt-1 max-w-3xl text-sm text-gray-600">BenefitX shows exclusive offers to people who have proved a work email. Send one of your offers for review, choose who can claim it, and track claims here. Codes are released one per person and are never published.</p>
      </div>
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      {!data ? (!error && <p className="text-sm text-gray-500">Loading…</p>) : (
        <>
          {!data.approved && <Notice kind="error">Your brand has not been approved yet. You can prepare offers, but you can send them to BenefitX only after approval.</Notice>}
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label="Live on BenefitX" value={n(live)} />
            <Stat label="Waiting for review" value={n(waiting)} />
            <Stat label="Codes claimed" value={n(claims)} sub={`${n(claims30)} in the last 30 days`} />
            <Stat label="Your offers" value={n(data.offers.length)} sub={`${n(listed.length)} sent to BenefitX`} />
          </div>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Your offers</h3>
              <p className="text-xs text-gray-500">Create or edit offers under <Link className="text-blue-600 hover:underline" to={offersPath}>{offersLabel}</Link>. You see totals only, never who claimed.</p>
            </div>
            {data.offers.length === 0 ? (
              <EmptyState title="No offers yet" body={`Create an offer under ${offersLabel} first, then come back to send it to BenefitX.`} />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>Offer</th>
                      <th className={thClass}>On BenefitX</th>
                      <th className={`${thClass} text-right`}>Claimed</th>
                      <th className={`${thClass} text-right`}>Codes left</th>
                      <th className={thClass}><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.offers.map((o) => {
                      const l = o.listing;
                      const items = actions(o);
                      const who = !l ? null : l.audience === 'selected_employers'
                        ? l.employer_ids.map((id) => employerName.get(id)).filter(Boolean) as string[] : null;
                      return (
                        <tr key={o.offer_id}>
                          <td className={`${tdClass} min-w-[16rem]`}>
                            <p className="font-medium text-gray-900">{o.title}</p>
                            <div className="mt-1 flex flex-wrap gap-1">
                              <Chip>{o.coupon_type === 'unique' ? 'One-time codes' : 'Shared code or link'}</Chip>
                              {o.valid_until && <Chip>Ends {formatDate(o.valid_until)}</Chip>}
                              {o.problem && <Chip tone="red" title={o.problem}>{o.problem}</Chip>}
                              {kind === 'brand' && (o.status === 'pending' || o.status === 'draft') && <Chip tone="amber" title="You can send it for review now. The BenefitX team switches it on when they approve it.">Not switched on yet</Chip>}
                            </div>
                          </td>
                          <td className={`${tdClass} min-w-[16rem]`}>
                            {!l ? <span className="text-sm text-gray-500">Not sent</span> : (
                              <>
                                <div className="flex flex-wrap gap-1">
                                  <Chip tone={STATUS[l.status].tone} title={STATUS[l.status].help}>{STATUS[l.status].label}</Chip>
                                  <Chip>{CATEGORY_LABEL[l.category]}</Chip>
                                  {l.audience === 'public' ? <Chip tone="teal">Everyone</Chip>
                                    : l.audience === 'students' ? <Chip tone="teal">Verified students</Chip>
                                    : !who ? <Chip tone="teal">Every verified employee</Chip>
                                    : who.slice(0, 3).map((w) => <Chip key={w} tone="teal">{w}</Chip>)}
                                  {who && who.length > 3 && <Chip tone="teal" title={who.slice(3).join(', ')}>+{who.length - 3} more</Chip>}
                                  {l.source !== kind && <Chip tone="blue">Listed by the BenefitX team</Chip>}
                                  {l.status === 'live' && l.verified_on && <Chip>Checked {formatDate(l.verified_on)}</Chip>}
                                </div>
                                {l.status === 'rejected' && l.review_note && <p className="mt-1 text-xs text-red-700">Reason: {l.review_note}</p>}
                                {l.status !== 'rejected' && <p className="mt-1 text-xs text-gray-500">{STATUS[l.status].help}</p>}
                              </>
                            )}
                          </td>
                          <td className={`${tdClass} text-right`}>{l ? n(l.claims) : '–'}</td>
                          <td className={`${tdClass} text-right`}>{o.codes_left == null ? 'No limit' : n(o.codes_left)}</td>
                          <td className={`${tdClass} text-right`}>
                            {items.length > 0 ? <Kebab label={`Actions for ${o.title}`} items={items} />
                              : !l && !data.approved ? <span className="text-xs text-gray-400">Waiting for brand approval</span>
                              : !l && o.problem ? <span className="text-xs text-gray-400">Fix the offer first</span> : null}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </Card>

          <BenefitxReport kind={kind} onAskFeature={(id, title) => setFeatureAsk({ id, title })} />
        </>
      )}

      {featureAsk && <FeatureModal title={featureAsk.title} onClose={() => setFeatureAsk(null)}
        onSend={async (msg) => {
          setError(''); setSuccess('');
          try {
            const r = await call<{ ref: string }>(`benefitx_${kind}_feature_request`, { p_listing: featureAsk.id, p_message: msg });
            setFeatureAsk(null);
            setSuccess(`Request sent (reference ${r.ref}). The BenefitX team will reply by email with dates and price.`);
          } catch (e) { setError((e as Error).message); }
        }} />}

      {submitting && data && <SubmitModal offer={submitting} employers={data.employers} onClose={() => setSubmitting(null)}
        onSave={async (v) => {
          if (await run('Sent to the BenefitX team for review.', () => call(`benefitx_${kind}_submit`, {
            p_offer: submitting.offer_id, p_category: v.category, p_audience: v.audience, p_employers: v.employers, p_comparison: v.comparison || null,
          }))) setSubmitting(null);
        }} />}
      {addingCodes && <CodesModal offer={addingCodes} onClose={() => setAddingCodes(null)}
        onSave={async (codes, expires) => {
          setError(''); setSuccess('');
          try {
            const r = await call<CodesResult>(`benefitx_${kind}_add_codes`, { p_offer: addingCodes.offer_id, p_codes: codes, p_expires: expires });
            await load();
            setSuccess(`${n(r.added)} ${r.added === 1 ? 'code' : 'codes'} added${r.already_there ? `, ${n(r.already_there)} were already there` : ''}. ${n(r.codes_left)} unused codes now.`);
            setAddingCodes(null);
          } catch (e) { setError((e as Error).message); }
        }} />}
      {removing?.listing && (() => {
        const l = removing.listing;
        const takeDown = l.status === 'live' || l.status === 'approved';
        return <ConfirmModal
          title={takeDown ? `Take down "${removing.title}"` : `Withdraw "${removing.title}"`}
          action={takeDown ? 'Take down' : 'Withdraw'}
          body={takeDown
            ? 'It stops showing on BenefitX straight away. People who already claimed keep their codes. To put it back, ask the BenefitX team.'
            : 'The submission is removed. You can send the offer again later.'}
          onClose={() => setRemoving(null)}
          onConfirm={async () => { if (await run(takeDown ? 'Taken down from BenefitX.' : 'Submission withdrawn.', () => call(`benefitx_${kind}_withdraw`, { p_listing: l.id }))) setRemoving(null); }} />;
      })()}
    </DashboardLayout>
  );
}

function FeatureModal({ title, onClose, onSend }: { title: string; onClose: () => void; onSend: (msg: string) => Promise<void> }) {
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={`Feature "${title}"`} onClose={onClose}
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" disabled={busy} onClick={async () => { setBusy(true); await onSend(msg); setBusy(false); }}>{busy ? 'Sending…' : 'Send request'}</Button></>}>
      <p className="text-sm text-gray-600">Featured offers are shown first on the home page, their category and your brand page for the dates agreed. They are always labelled "Sponsored", on the site and to AI assistants. The BenefitX team will reply with available dates and the price.</p>
      <label className={`${labelClass} mt-4`} htmlFor="ft-msg">Anything we should know? <span className="font-normal text-gray-400">(optional)</span></label>
      <textarea id="ft-msg" className={`${inputClass} min-h-[100px]`} maxLength={2000} value={msg} onChange={(e) => setMsg(e.target.value)} placeholder="e.g. Preferred dates, a sale you are running" />
    </Modal>
  );
}

export function BenefitxStore() { return <BenefitxPortal kind="store" />; }
export function BenefitxBrand() { return <BenefitxPortal kind="brand" />; }
