import { useEffect, useMemo, useState } from 'react';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { fetchAlertReport, fetchMembers, formatDate, type AlertReport, type MemberRow } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Notice, inputClass, tdClass, thClass } from './ui';

export function BenefitxEmployees() {
  const [members, setMembers] = useState<MemberRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [employer, setEmployer] = useState('all');
  const [alerts, setAlerts] = useState<AlertReport | null>(null);

  useEffect(() => {
    fetchMembers()
      .then(setMembers)
      .catch((e) => setError((e as Error).message))
      .finally(() => setLoading(false));
    fetchAlertReport(30).then(setAlerts);
  }, []);

  const byEmployer = useMemo(() => {
    const map = new Map<string, { name: string; total: number; verified: number; claims: number }>();
    members.forEach((m) => {
      const key = m.employer_id || 'none';
      const row = map.get(key) || { name: m.employer_name || `Unknown employer (@${m.domain})`, total: 0, verified: 0, claims: 0 };
      row.total += 1;
      if (m.verified_at) row.verified += 1;
      row.claims += m.claims;
      map.set(key, row);
    });
    return [...map.entries()].sort((a, b) => b[1].total - a[1].total);
  }, [members]);

  const visible = employer === 'all' ? members : members.filter((m) => (m.employer_id || 'none') === employer);

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Employees"
        subtitle="People who signed up on BenefitX with a work email. Addresses are masked; the full address never reaches this screen."
      />

      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}

      {alerts && <AlertsCard r={alerts} />}

      {loading ? (
        <Card><p className="py-6 text-center text-sm text-gray-500">Loading employees…</p></Card>
      ) : members.length === 0 ? (
        <Card padding="none">
          <EmptyState
            title="No employees yet"
            body="This fills up once work-email sign-in on the BenefitX site is connected to RewardHub. That is the next build step; nothing is wrong here."
          />
        </Card>
      ) : (
        <>
          <div className="mb-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {byEmployer.slice(0, 8).map(([id, s]) => (
              <Card key={id} padding="sm">
                <p className="truncate text-sm font-semibold text-gray-900">{s.name}</p>
                <p className="mt-1 text-2xl font-bold text-gray-900">{s.verified}</p>
                <p className="text-xs text-gray-500">verified of {s.total} signed up · {s.claims} codes claimed</p>
              </Card>
            ))}
          </div>

          <div className="mb-3 flex items-center gap-2">
            <label htmlFor="bx-emp-filter" className="text-sm text-gray-600">Employer</label>
            <select id="bx-emp-filter" value={employer} onChange={(e) => setEmployer(e.target.value)} className={`${inputClass} w-auto`}>
              <option value="all">All ({members.length})</option>
              {byEmployer.map(([id, s]) => <option key={id} value={id}>{s.name} ({s.total})</option>)}
            </select>
          </div>

          <Card padding="none">
            <div className="overflow-x-auto">
              <table className="min-w-full divide-y divide-gray-200">
                <thead className="bg-gray-50">
                  <tr>
                    <th className={thClass}>Work email</th>
                    <th className={thClass}>Employer</th>
                    <th className={thClass}>Signed up</th>
                    <th className={thClass}>Verified</th>
                    <th className={thClass}>Codes claimed</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-gray-100">
                  {visible.map((m) => (
                    <tr key={m.id}>
                      <td className={`${tdClass} font-mono text-xs`}>{m.email_masked}</td>
                      <td className={tdClass}>
                        {m.employer_name ? <Chip tone="blue">{m.employer_name}</Chip> : <Chip tone="amber">Domain not on the employer list</Chip>}
                      </td>
                      <td className={tdClass}>{formatDate(m.created_at)}</td>
                      <td className={tdClass}>
                        {m.verified_at ? <Chip tone="green">{formatDate(m.verified_at)}</Chip> : <Chip>Not yet</Chip>}
                      </td>
                      <td className={tdClass}>{m.claims}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {members.length >= 1000 && (
              <p className="border-t border-gray-100 px-4 py-2 text-xs text-gray-500">Showing the latest 1,000.</p>
            )}
          </Card>
        </>
      )}
    </BenefitxLayout>
  );
}

const KIND_LABEL = { new_offers: 'New-offer alerts', expiring: 'End-date reminders', digest: 'Weekly round-up' } as const;

/** Who follows what, and the alert emails of the last 30 days. */
function AlertsCard({ r }: { r: AlertReport }) {
  const off = r.switched_off;
  return (
    <Card padding="sm" className="mb-4">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <p className="text-sm font-semibold text-gray-900">Alerts</p>
          <p className="mt-1 text-xs text-gray-500">{r.members_following} {r.members_following === 1 ? 'employee follows' : 'employees follow'} brands or categories ({r.follows} follows in all).</p>
          <div className="mt-2 flex max-w-xl flex-wrap gap-1">
            {r.top.length === 0 ? <Chip>Nobody follows anything yet</Chip> : r.top.map((t) => (
              <Chip key={`${t.kind}:${t.target}`} tone={t.kind === 'brand' ? 'blue' : 'teal'} title={t.kind === 'brand' ? 'Brand' : 'Category'}>{t.target.replace(/-/g, ' ')} · {t.n}</Chip>
            ))}
          </div>
        </div>
        <div className="text-xs text-gray-600">
          <p className="mb-1 font-medium text-gray-900">Emails, last {r.days} days</p>
          {(Object.keys(KIND_LABEL) as (keyof typeof KIND_LABEL)[]).map((k) => {
            const e = r.emails[k];
            return (
              <p key={k} className="flex items-center gap-1.5 py-0.5">
                <span className="w-36">{KIND_LABEL[k]}</span>
                <Chip tone={e?.sent ? 'green' : 'gray'}>{e?.sent ?? 0} sent</Chip>
                {!!e?.failed && <Chip tone="red">{e.failed} failed</Chip>}
                {!!off[k] && <Chip tone="amber" title="Employees who switched this email off">{off[k]} switched off</Chip>}
              </p>
            );
          })}
          {Object.keys(r.emails).length === 0 && <p className="mt-1 text-gray-500">No emails yet: they start once the mail service key is set on the BenefitX site.</p>}
        </div>
      </div>
    </Card>
  );
}
