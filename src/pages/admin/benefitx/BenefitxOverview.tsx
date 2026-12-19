import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { ArrowRight } from 'lucide-react';
import { Card } from '../../../components/ui/Card';
import { DashboardLayout } from '../../../components/layouts/DashboardLayout';
import { adminMenuItems } from '../adminMenuItems';
import { fetchOverview, CHECK_WINDOW_DAYS, type Overview } from './benefitxApi';
import { BenefitxHeader, Notice, tdClass, thClass } from './ui';

const RANGES = [7, 30, 90];

const SOURCE_LABEL: Record<string, string> = {
  search: 'Search engines',
  ai: 'AI assistants',
  social: 'Social',
  direct: 'Direct',
  internal: 'Inside the site',
  other: 'Other sites',
};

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

function Todo({ count, text, to, cta }: { count?: number; text: string; to: string; cta: string }) {
  if (count === 0) return null;
  return (
    <li className="flex items-center justify-between gap-3 py-2">
      <span className="text-sm text-gray-800">{count !== undefined && <span className="font-bold">{count} </span>}{text}</span>
      <Link to={to} className="inline-flex items-center gap-1 text-sm font-medium text-blue-600 hover:underline">
        {cta} <ArrowRight className="h-3.5 w-3.5" />
      </Link>
    </li>
  );
}

export function BenefitxOverview() {
  const [days, setDays] = useState(30);
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    let live = true;
    setError('');
    fetchOverview(days)
      .then((d) => { if (live) setData(d); })
      .catch((e) => { if (live) setError((e as Error).message); });
    return () => { live = false; };
  }, [days]);

  const l = data?.listings || {};
  const submitted = l.submitted ?? 0;
  const ready = l.approved ?? 0;
  const live = l.live ?? 0;
  const nothingToDo = data && submitted === 0 && ready === 0 && data.stale_live === 0 && data.employers > 0 && live > 0;
  const maxDay = Math.max(1, ...(data?.per_day || []).map((d) => d.views));
  const noTraffic = data && data.views === 0 && data.crawlers.length === 0;

  return (
    <DashboardLayout menuItems={adminMenuItems} title="BenefitX">
      <BenefitxHeader
        title="Overview"
        subtitle="Corporate-employee offers, run on RewardHub offers and codes."
        actions={
          <div className="flex rounded-lg border border-gray-200 bg-white p-0.5" role="group" aria-label="Period">
            {RANGES.map((r) => (
              <button
                key={r}
                onClick={() => setDays(r)}
                aria-pressed={days === r}
                className={`rounded-md px-2.5 py-1 text-xs font-medium ${days === r ? 'bg-blue-600 text-white' : 'text-gray-600 hover:bg-gray-50'}`}
              >
                {r} days
              </button>
            ))}
          </div>
        }
      />

      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}

      {!data && !error ? (
        <Card><p className="py-6 text-center text-sm text-gray-500">Loading overview…</p></Card>
      ) : data && (
        <>
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <Stat label="Live offers" value={n(live)} sub={`${n(ready)} ready · ${n(l.paused)} paused`} />
            <Stat label="Employers" value={n(data.employers)} sub="shown on BenefitX" />
            <Stat label="Verified employees" value={n(data.members_verified)} sub={`${n(data.members_new)} signed up in ${data.days} days`} />
            <Stat label="Codes claimed" value={n(data.claims)} sub={`${n(data.redeemed)} used at the brand · ${data.days} days`} />
          </div>

          <div className="mt-4 grid gap-4 lg:grid-cols-3">
            <Card className="lg:col-span-1">
              <h3 className="text-sm font-bold text-gray-900">Needs attention</h3>
              {nothingToDo ? (
                <p className="mt-2 text-sm text-gray-500">Nothing right now.</p>
              ) : (
                <ul className="mt-1 divide-y divide-gray-100">
                  {data.employers === 0 && <Todo text="Add the employers whose staff can sign up" to="/admin/benefitx/employers" cta="Add" />}
                  {live + ready + submitted === 0 && <Todo text="Add offers from RewardHub" to="/admin/benefitx/listings" cta="Add" />}
                  <Todo count={submitted} text={`offer${submitted === 1 ? '' : 's'} awaiting review`} to="/admin/benefitx/listings" cta="Review" />
                  <Todo count={ready} text={`offer${ready === 1 ? ' is' : 's are'} ready but not live`} to="/admin/benefitx/listings" cta="Open" />
                  <Todo count={data.stale_live} text={`live offer${data.stale_live === 1 ? '' : 's'} not checked in ${CHECK_WINDOW_DAYS} days`} to="/admin/benefitx/listings" cta="Check" />
                </ul>
              )}
            </Card>

            <Card className="lg:col-span-2">
              <div className="flex items-baseline justify-between">
                <h3 className="text-sm font-bold text-gray-900">Site visits</h3>
                <p className="text-xs text-gray-500">
                  {n(data.views)} page views · {n(data.visitors)} visitors · {n(data.unlock_clicks)} unlock clicks
                </p>
              </div>
              {noTraffic ? (
                <p className="mt-3 text-sm text-gray-500">
                  No visits recorded yet. Tracking starts once the BenefitX site is connected to RewardHub, which is the next build step.
                </p>
              ) : (
                <div className="mt-3 flex h-28 items-end gap-0.5" role="img" aria-label={`Page views per day for the last ${data.days} days`}>
                  {data.per_day.map((d) => (
                    <div
                      key={d.day}
                      title={`${d.day}: ${d.views} views`}
                      className="flex-1 rounded-t bg-blue-500"
                      style={{ height: `${Math.max(3, (d.views / maxDay) * 100)}%` }}
                    />
                  ))}
                </div>
              )}
            </Card>
          </div>

          {!noTraffic && (
            <div className="mt-4 grid gap-4 lg:grid-cols-3">
              <Card padding="none" className="lg:col-span-2">
                <h3 className="px-4 pt-4 text-sm font-bold text-gray-900">Top pages</h3>
                <div className="overflow-x-auto">
                  <table className="mt-2 min-w-full divide-y divide-gray-200">
                    <thead className="bg-gray-50">
                      <tr>
                        <th className={thClass}>Page</th>
                        <th className={`${thClass} text-right`}>Views</th>
                        <th className={`${thClass} text-right`}>Visitors</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-gray-100">
                      {data.top_pages.map((p) => (
                        <tr key={p.path}>
                          <td className={`${tdClass} font-mono text-xs`}>{p.path}</td>
                          <td className={`${tdClass} text-right`}>{n(p.views)}</td>
                          <td className={`${tdClass} text-right`}>{n(p.visitors)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </Card>

              <div className="space-y-4">
                <Card>
                  <h3 className="text-sm font-bold text-gray-900">Where visitors come from</h3>
                  <ul className="mt-2 space-y-1.5">
                    {data.sources.map((s) => (
                      <li key={s.source} className="flex justify-between text-sm">
                        <span className="text-gray-700">{SOURCE_LABEL[s.source] || s.source}</span>
                        <span className="font-semibold text-gray-900">{n(s.views)}</span>
                      </li>
                    ))}
                  </ul>
                </Card>
                <Card>
                  <h3 className="text-sm font-bold text-gray-900">Search and AI crawlers</h3>
                  {data.crawlers.length === 0 ? (
                    <p className="mt-2 text-sm text-gray-500">None seen in this period.</p>
                  ) : (
                    <ul className="mt-2 space-y-1.5">
                      {data.crawlers.map((c) => (
                        <li key={c.bot} className="flex justify-between text-sm">
                          <span className="text-gray-700">{c.bot}</span>
                          <span className="font-semibold text-gray-900">{n(c.hits)}</span>
                        </li>
                      ))}
                    </ul>
                  )}
                </Card>
              </div>
            </div>
          )}
        </>
      )}
    </DashboardLayout>
  );
}
