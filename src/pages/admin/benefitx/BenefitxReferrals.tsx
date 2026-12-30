import { useCallback, useEffect, useState } from 'react';
import { Plus } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import {
  fetchReferralReport, formatDate, saveMilestone, setAwardGiven,
  type AwardRow, type MilestoneRow, type ReferralReport,
} from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const RANGES = [7, 30, 90];
const n = (v: number | undefined) => (v ?? 0).toLocaleString('en-IN');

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

function MilestoneModal({ row, onClose, onSave }: { row: MilestoneRow | null; onClose: () => void; onSave: (m: { id: string | null; needed: number; title: string; reward: string; bonus: number; is_active: boolean }) => Promise<void> }) {
  const [needed, setNeeded] = useState(row ? String(row.needed) : '');
  const [title, setTitle] = useState(row?.title ?? '');
  const [reward, setReward] = useState(row?.reward ?? '');
  const [bonus, setBonus] = useState(String(row?.bonus ?? 0));
  const [busy, setBusy] = useState(false);
  const count = Number(needed);
  const extra = Number(bonus || 0);
  const locked = !!row && row.earned > 0;
  const valid = Number.isInteger(count) && count >= 1 && count <= 10000 && title.trim().length >= 2 && reward.trim().length >= 2 && Number.isInteger(extra) && extra >= 0 && extra <= 1000000;

  return (
    <Modal
      title={row ? 'Edit milestone' : 'Add milestone'}
      onClose={onClose}
      footer={
        <>
          <Button variant="secondary" onClick={onClose}>Cancel</Button>
          <Button
            disabled={!valid || busy}
            onClick={async () => {
              setBusy(true);
              await onSave({ id: row?.id ?? null, needed: count, title: title.trim(), reward: reward.trim(), bonus: extra, is_active: row?.is_active ?? true });
              setBusy(false);
            }}
          >
            {busy ? 'Saving…' : 'Save'}
          </Button>
        </>
      }
    >
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="ms-needed">Colleagues verified</label>
          <input id="ms-needed" className={inputClass} type="number" min={1} max={10000} inputMode="numeric" value={needed} disabled={locked} onChange={(e) => setNeeded(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">
            {locked ? 'People have already reached this milestone, so its number is fixed. Pause it and add a new one to change it.' : 'How many invited colleagues must verify a work email to reach this.'}
          </p>
        </div>
        <div>
          <label className={labelClass} htmlFor="ms-title">Name shown to employees</label>
          <input id="ms-title" className={inputClass} maxLength={80} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="e.g. First three colleagues" />
        </div>
        <div>
          <label className={labelClass} htmlFor="ms-reward">Reward shown to employees</label>
          <input id="ms-reward" className={inputClass} maxLength={200} value={reward} onChange={(e) => setReward(e.target.value)} placeholder="e.g. ₹250 gift card" />
          <p className="mt-1 text-xs text-gray-500">Only promise what you will send. Anyone who already has enough invites reaches a new milestone straight away.</p>
        </div>
        <div>
          <label className={labelClass} htmlFor="ms-bonus">Bonus points (optional)</label>
          <input id="ms-bonus" className={inputClass} type="number" min={0} max={1000000} inputMode="numeric" value={bonus} disabled={locked} onChange={(e) => setBonus(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">Added to the employee's points when they reach this, to spend in the rewards store. Leave at 0 for none.</p>
        </div>
      </div>
    </Modal>
  );
}

function GiveModal({ award, onClose, onSave }: { award: AwardRow; onClose: () => void; onSave: (note: string) => Promise<void> }) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  return (
    <Modal
      title="Mark reward as sent"
      onClose={onClose}
      footer={
        <>
          <Button variant="secondary" onClick={onClose}>Cancel</Button>
          <Button disabled={busy} onClick={async () => { setBusy(true); await onSave(note); setBusy(false); }}>{busy ? 'Saving…' : 'Mark as sent'}</Button>
        </>
      }
    >
      <p className="text-sm text-gray-700"><b>{award.reward}</b> for {award.email}.</p>
      <p className="mt-1 text-xs text-gray-500">This only records that you sent it. The employee then sees "Reward sent" on their invite page. It does not send anything.</p>
      <label className={`${labelClass} mt-4`} htmlFor="give-note">Note (optional, admins only)</label>
      <input id="give-note" className={inputClass} maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Gift card emailed 21 Dec" />
    </Modal>
  );
}

export function BenefitxReferrals() {
  const [days, setDays] = useState(30);
  const [data, setData] = useState<ReferralReport | null>(null);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [editing, setEditing] = useState<MilestoneRow | 'new' | null>(null);
  const [giving, setGiving] = useState<AwardRow | null>(null);

  const load = useCallback(async () => {
    try { setData(await fetchReferralReport(days)); }
    catch (e) { setError((e as Error).message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<void>) => {
    setError('');
    setSuccess('');
    try { await work(); await load(); setSuccess(done); return true; }
    catch (e) { setError((e as Error).message); return false; }
  };

  const t = data?.totals;
  const rate = t && t.clicks > 0 ? `${Math.round((t.referrals / t.clicks) * 100)}% of link opens` : undefined;
  const share = t && t.verified > 0 ? `${Math.round((t.referrals / t.verified) * 100)}% of sign-ins in this period` : undefined;

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Referrals"
        subtitle="Employees invite colleagues with a personal link. An invite counts once, when the colleague verifies a work email for the first time."
        actions={
          <div className="flex rounded-lg border border-gray-200 bg-white p-0.5" role="group" aria-label="Period">
            {RANGES.map((r) => (
              <button key={r} type="button" onClick={() => setDays(r)} aria-pressed={days === r}
                className={`rounded-md px-3 py-1.5 text-sm font-medium ${days === r ? 'bg-blue-600 text-white' : 'text-gray-600 hover:bg-gray-50'}`}>
                {r} days
              </button>
            ))}
          </div>
        }
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      {!data ? (!error && <p className="text-sm text-gray-500">Loading…</p>) : (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label="Invite links opened" value={n(t?.clicks)} />
            <Stat label="Colleagues verified by invite" value={n(t?.referrals)} sub={rate} />
            <Stat label="Employees who invited" value={n(t?.referrers)} sub={share} />
            <Stat label="Rewards to send" value={n(t?.awards_open)} sub={`${n(t?.all_time)} invites all time`} />
          </div>

          <Section
            title="Milestones"
            note="What employees earn for inviting colleagues. Shown on their invite page."
            action={<Button size="sm" onClick={() => setEditing('new')}><Plus className="mr-1 h-4 w-4" />Add milestone</Button>}
          >
            {data.milestones.length === 0 ? (
              <EmptyState title="No milestones yet" body="Employees can already share their link and their count is kept. Add a milestone to tell them what they earn." />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>Milestone</th>
                      <th className={`${thClass} text-right`}>Colleagues needed</th>
                      <th className={`${thClass} text-right`}>Reached by</th>
                      <th className={`${thClass} text-right`}>Rewards sent</th>
                      <th className={thClass}><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.milestones.map((m) => (
                      <tr key={m.id}>
                        <td className={`${tdClass} min-w-[16rem]`}>
                          <p className="font-medium text-gray-900">{m.title}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            <Chip tone="teal">{m.reward}</Chip>
                            {m.bonus > 0 && <Chip tone="blue">+{n(m.bonus)} points</Chip>}
                            {m.is_active ? <Chip tone="green">Shown to employees</Chip> : <Chip>Paused</Chip>}
                            {m.earned - m.given > 0 && <Chip tone="amber">{n(m.earned - m.given)} to send</Chip>}
                          </div>
                        </td>
                        <td className={`${tdClass} text-right`}>{n(m.needed)}</td>
                        <td className={`${tdClass} text-right`}>{n(m.earned)}</td>
                        <td className={`${tdClass} text-right`}>{n(m.given)}</td>
                        <td className={`${tdClass} text-right`}>
                          <Kebab
                            label={`Actions for ${m.title}`}
                            items={[
                              { label: 'Edit…', onSelect: () => setEditing(m) },
                              m.is_active
                                ? { label: 'Pause', onSelect: () => run('Milestone paused. People who already reached it still see it.', () => saveMilestone({ ...m, is_active: false })) }
                                : { label: 'Show to employees', onSelect: () => run('Milestone is shown to employees again.', () => saveMilestone({ ...m, is_active: true })) },
                            ]}
                          />
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Section>

          <Section title="Rewards" note="Milestones employees have reached. Send the reward yourself, then mark it as sent.">
            {data.awards.length === 0 ? (
              <EmptyState title="Nothing to send" body="When an employee reaches a milestone it appears here." />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>Employee</th>
                      <th className={thClass}>Milestone</th>
                      <th className={thClass}>Reached</th>
                      <th className={thClass}><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.awards.map((a) => (
                      <tr key={a.id}>
                        <td className={tdClass}>
                          <p className="font-medium text-gray-900">{a.email}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            {a.fulfilled_at ? <Chip tone="green">Sent {formatDate(a.fulfilled_at)}</Chip> : <Chip tone="amber">To send</Chip>}
                            {a.note && <Chip title={a.note}>{a.note.length > 40 ? `${a.note.slice(0, 40)}…` : a.note}</Chip>}
                          </div>
                        </td>
                        <td className={tdClass}>
                          <p>{a.title}</p>
                          <div className="mt-1"><Chip tone="teal">{a.reward}</Chip></div>
                        </td>
                        <td className={tdClass}>{formatDate(a.earned_at)}</td>
                        <td className={`${tdClass} text-right`}>
                          <Kebab
                            label={`Actions for ${a.email}`}
                            items={a.fulfilled_at
                              ? [{ label: 'Mark as not sent', onSelect: () => run('Reward is back on the to-send list.', () => setAwardGiven(a.id, false)) }]
                              : [{ label: 'Mark as sent…', onSelect: () => setGiving(a) }]}
                          />
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Section>

          <Section title="Top inviters" note="All-time counts. A high count from a single company address pattern is worth a look before sending a reward.">
            {data.top.length === 0 ? (
              <EmptyState title="No invites yet" body="This fills up once employees share their link and colleagues verify." />
            ) : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={thClass}>Employee</th>
                      <th className={`${thClass} text-right`}>Colleagues verified</th>
                      <th className={`${thClass} text-right`}>In this period</th>
                      <th className={thClass}>Last invite</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {data.top.map((r) => (
                      <tr key={r.member_id}>
                        <td className={tdClass}>
                          <p className="font-medium text-gray-900">{r.email}</p>
                          <div className="mt-1 flex flex-wrap gap-1">
                            {r.employer ? <Chip tone="blue">{r.employer}</Chip> : <Chip>Employer not listed</Chip>}
                            <Chip tone={r.same_domain === r.total ? 'gray' : 'teal'}>{n(r.same_domain)} same company · {n(r.total - r.same_domain)} other</Chip>
                            <Chip>{n(r.domains)} {r.domains === 1 ? 'email domain' : 'email domains'}</Chip>
                            {r.points !== 0 && <Chip tone="blue">{n(r.points)} points</Chip>}
                          </div>
                        </td>
                        <td className={`${tdClass} text-right`}>{n(r.total)}</td>
                        <td className={`${tdClass} text-right`}>{n(r.in_period)}</td>
                        <td className={tdClass}>{formatDate(r.last_at)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Section>
        </>
      )}

      {editing && (
        <MilestoneModal
          row={editing === 'new' ? null : editing}
          onClose={() => setEditing(null)}
          onSave={async (m) => { if (await run(m.id ? 'Milestone saved.' : 'Milestone added.', () => saveMilestone(m))) setEditing(null); }}
        />
      )}
      {giving && (
        <GiveModal
          award={giving}
          onClose={() => setGiving(null)}
          onSave={async (note) => { if (await run('Marked as sent. The employee now sees "Reward sent".', () => setAwardGiven(giving.id, true, note))) setGiving(null); }}
        />
      )}
    </BenefitxLayout>
  );
}
