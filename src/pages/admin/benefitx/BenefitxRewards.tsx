import { useCallback, useEffect, useState } from 'react';
import { Plus } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import {
  adjustPoints, fetchOfferChoices, fetchRewardsReport, formatDate, saveContest, savePointsPerInvite, saveStoreItem, setRedemption,
  type ContestInput, type ContestRow, type RedemptionRow, type RewardsReport, type StoreItem, type StoreItemInput,
} from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const n = (v: number | undefined | null) => (v ?? 0).toLocaleString('en-IN');
const whole = (v: string, min: number, max: number) => { const x = Number(v); return v.trim() !== '' && Number.isInteger(x) && x >= min && x <= max; };
/** A date-and-time field's value (India time) for a stored moment, and back. */
const toField = (iso: string) => new Date(new Date(iso).getTime() + 330 * 60000).toISOString().slice(0, 16);
const fromField = (v: string) => new Date(`${v}:00+05:30`).toISOString();

function Stat({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <Card padding="sm">
      <p className="text-xs font-medium text-gray-500">{label}</p>
      <p className="mt-1 text-2xl font-bold text-gray-900">{value}</p>
      {sub && <p className="mt-0.5 text-xs text-gray-500">{sub}</p>}
    </Card>
  );
}

function Section({ title, note, action, children }: { title: string; note: string; action?: React.ReactNode; children: React.ReactNode }) {
  return (
    <Card padding="none" className="mt-5">
      <div className="flex items-start justify-between gap-3 border-b border-gray-100 px-4 py-3">
        <div>
          <h3 className="text-sm font-semibold text-gray-900">{title}</h3>
          <p className="text-xs text-gray-500">{note}</p>
        </div>
        {action}
      </div>
      {children}
    </Card>
  );
}

function Footer({ onClose, onSave, disabled, busy, label = 'Save' }: { onClose: () => void; onSave: () => void; disabled: boolean; busy: boolean; label?: string }) {
  return (
    <>
      <Button variant="secondary" onClick={onClose}>Cancel</Button>
      <Button disabled={disabled || busy} onClick={onSave}>{busy ? 'Saving…' : label}</Button>
    </>
  );
}

function PointsModal({ current, onClose, onSave }: { current: number; onClose: () => void; onSave: (points: number) => Promise<void> }) {
  const [v, setV] = useState(String(current));
  const [busy, setBusy] = useState(false);
  return (
    <Modal title="Points for each invite" onClose={onClose}
      footer={<Footer onClose={onClose} busy={busy} disabled={!whole(v, 0, 100000)} onSave={async () => { setBusy(true); await onSave(Number(v)); setBusy(false); }} />}>
      <label className={labelClass} htmlFor="ppi">Points an employee earns when an invited colleague verifies</label>
      <input id="ppi" className={inputClass} type="number" min={0} max={100000} inputMode="numeric" value={v} onChange={(e) => setV(e.target.value)} />
      <p className="mt-2 text-xs text-gray-500">Set to 0 to switch points off. A change applies to invites from now on; points already earned stay as they are.</p>
    </Modal>
  );
}

function ItemModal({ row, onClose, onSave }: { row: StoreItem | null; onClose: () => void; onSave: (i: StoreItemInput) => Promise<void> }) {
  const [title, setTitle] = useState(row?.title ?? '');
  const [description, setDescription] = useState(row?.description ?? '');
  const [cost, setCost] = useState(String(row?.cost ?? 0));
  const [unlock, setUnlock] = useState(String(row?.unlock ?? 0));
  const [kind, setKind] = useState<'code' | 'manual'>(row?.kind ?? 'manual');
  const [offer, setOffer] = useState(row?.offer_id ?? '');
  const [stock, setStock] = useState(row?.stock == null ? '' : String(row.stock));
  const [per, setPer] = useState(String(row?.per_member ?? 1));
  const [offers, setOffers] = useState<{ id: string; title: string; coupon_type: string | null; status: string | null }[]>([]);
  const [busy, setBusy] = useState(false);
  useEffect(() => { fetchOfferChoices().then(setOffers).catch(() => setOffers([])); }, []);

  const valid = title.trim().length >= 2 && whole(cost, 0, 10000000) && whole(unlock, 0, 10000) && whole(per, 1, 100)
    && (kind === 'code' ? !!offer : stock.trim() === '' || whole(stock, 0, 1000000));
  const rule = Number(cost) > 0 && Number(unlock) > 0 ? `Unlocks at ${unlock} verified ${Number(unlock) === 1 ? 'colleague' : 'colleagues'}, then costs ${cost} points.`
    : Number(unlock) > 0 ? `Free once the employee has ${unlock} verified ${Number(unlock) === 1 ? 'colleague' : 'colleagues'}.`
    : Number(cost) > 0 ? `Any verified employee can redeem it for ${cost} points.`
    : 'Free for any verified employee. Add a cost or an unlock number unless you mean that.';

  return (
    <Modal title={row ? 'Edit reward' : 'Add reward'} onClose={onClose} wide
      footer={<Footer onClose={onClose} busy={busy} disabled={!valid} onSave={async () => {
        setBusy(true);
        await onSave({
          id: row?.id ?? null, title: title.trim(), description: description.trim() || null, cost: Number(cost), unlock: Number(unlock),
          kind, offer_id: kind === 'code' ? offer : null, stock: kind === 'manual' && stock.trim() !== '' ? Number(stock) : null,
          per_member: Number(per), is_active: row?.is_active ?? true,
        });
        setBusy(false);
      }} />}>
      <div className="grid gap-4 sm:grid-cols-2">
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="it-title">Reward name</label>
          <input id="it-title" className={inputClass} maxLength={80} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="e.g. ₹250 gift card" />
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="it-desc">Short description (optional)</label>
          <input id="it-desc" className={inputClass} maxLength={400} value={description} onChange={(e) => setDescription(e.target.value)} />
        </div>
        <div>
          <label className={labelClass} htmlFor="it-cost">Cost in points</label>
          <input id="it-cost" className={inputClass} type="number" min={0} inputMode="numeric" value={cost} onChange={(e) => setCost(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">0 means free.</p>
        </div>
        <div>
          <label className={labelClass} htmlFor="it-unlock">Unlocks at verified colleagues</label>
          <input id="it-unlock" className={inputClass} type="number" min={0} inputMode="numeric" value={unlock} onChange={(e) => setUnlock(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">0 means no unlock needed.</p>
        </div>
        <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-800 sm:col-span-2">{rule}</p>
        <div className="sm:col-span-2">
          <span className={labelClass}>How the employee gets it</span>
          <div className="flex flex-wrap gap-4 text-sm text-gray-700">
            <label className="flex items-center gap-2"><input type="radio" name="it-kind" checked={kind === 'manual'} onChange={() => setKind('manual')} />Our team sends it</label>
            <label className="flex items-center gap-2"><input type="radio" name="it-kind" checked={kind === 'code'} onChange={() => setKind('code')} />A code from a RewardHub offer, straight away</label>
          </div>
        </div>
        {kind === 'code' ? (
          <div className="sm:col-span-2">
            <label className={labelClass} htmlFor="it-offer">RewardHub offer</label>
            <select id="it-offer" className={inputClass} value={offer} onChange={(e) => setOffer(e.target.value)}>
              <option value="">Choose an offer…</option>
              {offers.map((o) => <option key={o.id} value={o.id}>{o.title}{o.coupon_type === 'unique' ? ' (one-time codes)' : ' (shared code)'}{o.status !== 'active' ? ` · ${o.status}` : ''}</option>)}
            </select>
            <p className="mt-1 text-xs text-gray-500">Stock is the offer's unused codes. The offer must be active, or the reward shows as none left.</p>
          </div>
        ) : (
          <div>
            <label className={labelClass} htmlFor="it-stock">How many you can give (optional)</label>
            <input id="it-stock" className={inputClass} type="number" min={0} inputMode="numeric" value={stock} onChange={(e) => setStock(e.target.value)} placeholder="No limit" />
          </div>
        )}
        <div>
          <label className={labelClass} htmlFor="it-per">Times one employee can redeem it</label>
          <input id="it-per" className={inputClass} type="number" min={1} max={100} inputMode="numeric" value={per} onChange={(e) => setPer(e.target.value)} />
        </div>
      </div>
    </Modal>
  );
}

function ContestModal({ row, onClose, onSave }: { row: ContestRow | null; onClose: () => void; onSave: (c: ContestInput) => Promise<void> }) {
  const [title, setTitle] = useState(row?.title ?? '');
  const [prize, setPrize] = useState(row?.prize ?? '');
  const [winners, setWinners] = useState(String(row?.winners ?? 3));
  const [starts, setStarts] = useState(row ? toField(row.starts_at) : '');
  const [ends, setEnds] = useState(row ? toField(row.ends_at) : '');
  const [busy, setBusy] = useState(false);
  const valid = title.trim().length >= 2 && prize.trim().length >= 2 && whole(winners, 1, 100) && !!starts && !!ends && ends > starts;
  return (
    <Modal title={row ? 'Edit contest' : 'Add contest'} onClose={onClose}
      footer={<Footer onClose={onClose} busy={busy} disabled={!valid} onSave={async () => {
        setBusy(true);
        await onSave({ id: row?.id ?? null, title: title.trim(), prize: prize.trim(), winners: Number(winners), starts_at: fromField(starts), ends_at: fromField(ends), is_active: row?.is_active ?? true });
        setBusy(false);
      }} />}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="ct-title">Contest name</label>
          <input id="ct-title" className={inputClass} maxLength={80} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="e.g. January invite contest" />
        </div>
        <div>
          <label className={labelClass} htmlFor="ct-prize">Prize shown to employees</label>
          <input id="ct-prize" className={inputClass} maxLength={200} value={prize} onChange={(e) => setPrize(e.target.value)} placeholder="e.g. ₹5,000 gift card each" />
          <p className="mt-1 text-xs text-gray-500">Only promise what you will give. Winners are not paid automatically.</p>
        </div>
        <div>
          <label className={labelClass} htmlFor="ct-winners">Number of winners</label>
          <input id="ct-winners" className={inputClass} type="number" min={1} max={100} inputMode="numeric" value={winners} onChange={(e) => setWinners(e.target.value)} />
        </div>
        <div className="grid gap-4 sm:grid-cols-2">
          <div>
            <label className={labelClass} htmlFor="ct-start">Starts (India time)</label>
            <input id="ct-start" className={inputClass} type="datetime-local" value={starts} onChange={(e) => setStarts(e.target.value)} />
          </div>
          <div>
            <label className={labelClass} htmlFor="ct-end">Ends (India time)</label>
            <input id="ct-end" className={inputClass} type="datetime-local" value={ends} onChange={(e) => setEnds(e.target.value)} />
          </div>
        </div>
        {!!starts && !!ends && ends <= starts && <p className="text-xs text-red-600">The contest must end after it starts.</p>}
      </div>
    </Modal>
  );
}

function AdjustModal({ onClose, onSave }: { onClose: () => void; onSave: (email: string, delta: number, note: string) => Promise<void> }) {
  const [email, setEmail] = useState('');
  const [delta, setDelta] = useState('');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const d = Number(delta);
  const valid = email.includes('@') && delta.trim() !== '' && Number.isInteger(d) && d !== 0 && Math.abs(d) <= 1000000 && note.trim().length >= 3;
  return (
    <Modal title="Add or remove points" onClose={onClose}
      footer={<Footer onClose={onClose} busy={busy} disabled={!valid} label="Apply" onSave={async () => { setBusy(true); await onSave(email.trim(), d, note.trim()); setBusy(false); }} />}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="ad-email">Employee's work email</label>
          <input id="ad-email" className={inputClass} type="email" value={email} onChange={(e) => setEmail(e.target.value)} />
        </div>
        <div>
          <label className={labelClass} htmlFor="ad-delta">Points</label>
          <input id="ad-delta" className={inputClass} type="number" inputMode="numeric" value={delta} onChange={(e) => setDelta(e.target.value)} placeholder="e.g. 200, or -200 to remove" />
        </div>
        <div>
          <label className={labelClass} htmlFor="ad-note">Reason (kept in the audit log)</label>
          <input id="ad-note" className={inputClass} maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} />
        </div>
      </div>
    </Modal>
  );
}

function NoteModal({ title, body, action, onClose, onSave }: { title: string; body: string; action: string; onClose: () => void; onSave: (note: string) => Promise<void> }) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={title} onClose={onClose}
      footer={<Footer onClose={onClose} busy={busy} disabled={false} label={action} onSave={async () => { setBusy(true); await onSave(note); setBusy(false); }} />}>
      <p className="text-sm text-gray-700">{body}</p>
      <label className={`${labelClass} mt-4`} htmlFor="rd-note">Note (optional, admins only)</label>
      <input id="rd-note" className={inputClass} maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} />
    </Modal>
  );
}

const REDEMPTION: Record<RedemptionRow['status'], { label: string; tone: 'green' | 'amber' | 'gray' | 'blue' }> = {
  issued: { label: 'Code given', tone: 'blue' },
  pending: { label: 'To send', tone: 'amber' },
  sent: { label: 'Sent', tone: 'green' },
  cancelled: { label: 'Cancelled, points returned', tone: 'gray' },
};

export function BenefitxRewards() {
  const [data, setData] = useState<RewardsReport | null>(null);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [points, setPoints] = useState(false);
  const [adjust, setAdjust] = useState(false);
  const [item, setItem] = useState<StoreItem | 'new' | null>(null);
  const [contest, setContest] = useState<ContestRow | 'new' | null>(null);
  const [act, setAct] = useState<{ row: RedemptionRow; to: 'sent' | 'cancelled' } | null>(null);

  const load = useCallback(async () => {
    try { setData(await fetchRewardsReport()); }
    catch (e) { setError((e as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<unknown>) => {
    setError('');
    setSuccess('');
    try { await work(); await load(); setSuccess(done); return true; }
    catch (e) { setError((e as Error).message); return false; }
  };

  const toSend = data?.redemptions.filter((r) => r.status === 'pending').length ?? 0;

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Rewards store"
        subtitle="What employees can redeem for inviting colleagues: with points, by reaching a number of verified colleagues, or both. Plus dated contests."
        actions={<Button variant="secondary" size="sm" onClick={() => setAdjust(true)}>Add or remove points</Button>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      {!data ? (!error && <p className="text-sm text-gray-500">Loading…</p>) : (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Card padding="sm">
              <p className="text-xs font-medium text-gray-500">Points for each invite</p>
              <p className="mt-1 text-2xl font-bold text-gray-900">{data.points_per_invite > 0 ? n(data.points_per_invite) : 'Off'}</p>
              <button type="button" className="mt-0.5 text-xs font-medium text-blue-600 hover:underline" onClick={() => setPoints(true)}>Change</button>
            </Card>
            <Stat label="Points earned" value={n(data.points.earned)} sub={`${n(data.points.spent)} spent`} />
            <Stat label="Points not yet spent" value={n(data.points.outstanding)} sub={data.points.holders === 1 ? '1 employee holds points' : `${n(data.points.holders)} employees hold points`} />
            <Stat label="Rewards to send" value={n(toSend)} />
          </div>

          <Section title="Rewards" note="A reward can cost points, unlock at a number of verified colleagues, or both."
            action={<Button size="sm" onClick={() => setItem('new')}><Plus className="mr-1 h-4 w-4" />Add reward</Button>}>
            {data.items.length === 0 ? (
              <EmptyState title="No rewards yet" body="Add the first reward. Until then the store page tells employees that rewards have not been announced." />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>Reward</th>
                      <th className={`${thClass} text-right`}>Redeemed</th>
                      <th className={`${thClass} text-right`}>Left</th>
                      <th className={thClass}><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.items.map((i) => (
                      <tr key={i.id}>
                        <td className={`${tdClass} min-w-[18rem]`}>
                          <p className="font-medium text-gray-900">{i.title}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            <Chip tone="blue">{i.cost > 0 ? `${n(i.cost)} points` : 'Free'}</Chip>
                            {i.unlock > 0 ? <Chip tone="teal">Unlocks at {n(i.unlock)} {i.unlock === 1 ? 'colleague' : 'colleagues'}</Chip> : <Chip>No unlock needed</Chip>}
                            <Chip title={i.offer_title ?? undefined}>{i.kind === 'code' ? `Code from: ${i.offer_title ?? 'offer'}` : 'Sent by team'}</Chip>
                            {i.is_active ? <Chip tone="green">In store</Chip> : <Chip>Hidden</Chip>}
                            {i.is_active && i.left === 0 && <Chip tone="red">None left</Chip>}
                            {i.to_send > 0 && <Chip tone="amber">{n(i.to_send)} to send</Chip>}
                            {i.per_member > 1 && <Chip>Up to {i.per_member} each</Chip>}
                          </div>
                        </td>
                        <td className={`${tdClass} text-right`}>{n(i.redeemed)}</td>
                        <td className={`${tdClass} text-right`}>{i.left == null ? 'No limit' : n(i.left)}</td>
                        <td className={`${tdClass} text-right`}>
                          <Kebab label={`Actions for ${i.title}`} items={[
                            { label: 'Edit…', onSelect: () => setItem(i) },
                            i.is_active
                              ? { label: 'Hide from store', onSelect: () => run('Reward hidden. Employees who already redeemed it keep it.', () => saveStoreItem({ ...i, is_active: false })) }
                              : { label: 'Show in store', onSelect: () => run('Reward is back in the store.', () => saveStoreItem({ ...i, is_active: true })) },
                          ]} />
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Section>

          <Section title="Redemptions" note="Rewards employees have redeemed. Send the ones marked To send yourself, then mark them as sent.">
            {data.redemptions.length === 0 ? (
              <EmptyState title="Nothing redeemed yet" body="When an employee redeems a reward it appears here." />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>Employee</th>
                      <th className={thClass}>Reward</th>
                      <th className={thClass}>Redeemed</th>
                      <th className={thClass}><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.redemptions.map((r) => (
                      <tr key={r.id}>
                        <td className={tdClass}>
                          <p className="font-medium text-gray-900">{r.email}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            <Chip tone={REDEMPTION[r.status].tone}>{REDEMPTION[r.status].label}</Chip>
                            {r.note && <Chip title={r.note}>{r.note.length > 40 ? `${r.note.slice(0, 40)}…` : r.note}</Chip>}
                          </div>
                        </td>
                        <td className={tdClass}>
                          <p>{r.title}</p>
                          <div className="mt-1"><Chip tone="blue">{r.cost > 0 ? `${n(r.cost)} points` : 'Free'}</Chip></div>
                        </td>
                        <td className={tdClass}>{formatDate(r.created_at)}</td>
                        <td className={`${tdClass} text-right`}>
                          {(r.status === 'pending' || r.status === 'sent') && <Kebab label={`Actions for ${r.email}`} items={
                            r.status === 'pending' ? [
                              { label: 'Mark as sent…', onSelect: () => setAct({ row: r, to: 'sent' }) },
                              { label: 'Cancel and return points…', danger: true, onSelect: () => setAct({ row: r, to: 'cancelled' }) },
                            ] : [
                              { label: 'Mark as not sent', onSelect: () => run('Back on the to-send list.', () => setRedemption(r.id, 'pending')) },
                            ]
                          } />}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Section>

          <Section title="Contests" note="A dated leaderboard of invites with a prize. Employees see initials only; you see addresses. Winners are confirmed and paid by you."
            action={<Button size="sm" onClick={() => setContest('new')}><Plus className="mr-1 h-4 w-4" />Add contest</Button>}>
            {data.contests.length === 0 ? (
              <EmptyState title="No contests yet" body="Add a contest to give the top inviters in a period a prize." />
            ) : (
              <div className="divide-y divide-gray-100">
                {data.contests.map((c) => (
                  <div key={c.id} className="px-4 py-3">
                    <div className="flex items-start justify-between gap-3">
                      <div className="min-w-0">
                        <p className="text-sm font-medium text-gray-900">{c.title}</p>
                        <div className="mt-1 flex flex-wrap gap-1">
                          {!c.is_active ? <Chip>Hidden</Chip> : c.state === 'live' ? <Chip tone="green">Running</Chip> : c.state === 'upcoming' ? <Chip tone="blue">Not started</Chip> : <Chip>Ended</Chip>}
                          <Chip>{formatDate(c.starts_at)} to {formatDate(c.ends_at)}</Chip>
                          <Chip tone="teal">{c.prize}</Chip>
                          <Chip>Top {c.winners} win</Chip>
                          <Chip>{n(c.entrants)} taking part</Chip>
                        </div>
                      </div>
                      <Kebab label={`Actions for ${c.title}`} items={[
                        { label: 'Edit…', onSelect: () => setContest(c) },
                        c.is_active
                          ? { label: 'Hide from employees', onSelect: () => run('Contest hidden.', () => saveContest({ ...c, is_active: false })) }
                          : { label: 'Show to employees', onSelect: () => run('Contest is shown to employees.', () => saveContest({ ...c, is_active: true })) },
                      ]} />
                    </div>
                    {c.leaders.length > 0 && (
                      <ol className="mt-3 space-y-1 text-sm text-gray-700">
                        {c.leaders.map((l) => (
                          <li key={l.rank} className="flex flex-wrap items-center gap-2">
                            <span className="w-5 text-xs font-semibold text-gray-400">{l.rank}</span>
                            <span className="font-medium text-gray-900">{l.email}</span>
                            <Chip tone={l.rank <= c.winners ? 'green' : 'gray'}>{n(l.invites)} verified</Chip>
                            <Chip>{n(l.domains)} {l.domains === 1 ? 'email domain' : 'email domains'}</Chip>
                          </li>
                        ))}
                      </ol>
                    )}
                  </div>
                ))}
              </div>
            )}
          </Section>
        </>
      )}

      {points && data && <PointsModal current={data.points_per_invite} onClose={() => setPoints(false)}
        onSave={async (p) => { if (await run(p > 0 ? `Each new invite now earns ${n(p)} points.` : 'Points are switched off for new invites.', () => savePointsPerInvite(p))) setPoints(false); }} />}
      {adjust && <AdjustModal onClose={() => setAdjust(false)}
        onSave={async (email, delta, note) => { if (await run('Points updated.', () => adjustPoints(email, delta, note))) setAdjust(false); }} />}
      {item && <ItemModal row={item === 'new' ? null : item} onClose={() => setItem(null)}
        onSave={async (i) => { if (await run(i.id ? 'Reward saved.' : 'Reward added to the store.', () => saveStoreItem(i))) setItem(null); }} />}
      {contest && <ContestModal row={contest === 'new' ? null : contest} onClose={() => setContest(null)}
        onSave={async (c) => { if (await run(c.id ? 'Contest saved.' : 'Contest added.', () => saveContest(c))) setContest(null); }} />}
      {act && <NoteModal
        title={act.to === 'sent' ? 'Mark reward as sent' : 'Cancel redemption'}
        action={act.to === 'sent' ? 'Mark as sent' : 'Cancel and return points'}
        body={act.to === 'sent'
          ? `${act.row.title} for ${act.row.email}. This only records that you sent it; nothing is sent from here.`
          : `${act.row.title} for ${act.row.email}. ${act.row.cost > 0 ? `${n(act.row.cost)} points go back to the employee.` : 'It was free, so no points move.'} This cannot be undone.`}
        onClose={() => setAct(null)}
        onSave={async (note) => { if (await run(act.to === 'sent' ? 'Marked as sent.' : 'Cancelled and points returned.', () => setRedemption(act.row.id, act.to, note))) setAct(null); }} />}
    </BenefitxLayout>
  );
}
