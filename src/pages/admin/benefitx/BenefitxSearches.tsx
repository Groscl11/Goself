import { useEffect, useState } from 'react';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { fetchSearchReport, type SearchReport, type SearchRow } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Notice, tdClass, thClass } from './ui';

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

function Rows({ rows, gaps }: { rows: SearchRow[]; gaps?: boolean }) {
  return (
    <div className="overflow-x-auto">
      <table className="min-w-full divide-y divide-gray-200">
        <thead className="bg-gray-50">
          <tr>
            <th className={thClass}>Search</th>
            <th className={`${thClass} text-right`}>{gaps ? 'Times with no result' : 'Searches'}</th>
            <th className={`${thClass} text-right`}>People</th>
            {!gaps && <th className={`${thClass} text-right`}>Offers shown</th>}
            {!gaps && <th className={`${thClass} text-right`}>Led to Unlock</th>}
          </tr>
        </thead>
        <tbody className="divide-y divide-gray-100">
          {rows.map((r) => (
            <tr key={r.norm}>
              <td className={`${tdClass} min-w-[16rem]`}>
                <p className="font-medium text-gray-900">{r.sample}</p>
                <div className="mt-1 flex flex-wrap gap-1">
                  {r.from_ai > 0 && <Chip tone="blue">{n(r.from_ai)} via AI assistants</Chip>}
                  {!gaps && r.zero > 0 && <Chip tone="amber">{n(r.zero)} with no result</Chip>}
                </div>
              </td>
              <td className={`${tdClass} text-right`}>{n(gaps ? r.zero : r.searches)}</td>
              <td className={`${tdClass} text-right`}>{n(r.visitors)}</td>
              {!gaps && <td className={`${tdClass} text-right`}>{r.avg_results}</td>}
              {!gaps && <td className={`${tdClass} text-right`}>{r.led_to_unlock > 0 ? <Chip tone="green">{n(r.led_to_unlock)}</Chip> : '0'}</td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function BenefitxSearches() {
  const [days, setDays] = useState(30);
  const [data, setData] = useState<SearchReport | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    let live = true;
    setError('');
    fetchSearchReport(days)
      .then((d) => { if (live) setData(d); })
      .catch((e) => { if (live) setError((e as Error).message); });
    return () => { live = false; };
  }, [days]);

  const t = data?.totals;
  const rate = t && t.searches > 0 ? `${Math.round((t.led_to_unlock / t.searches) * 100)}% of searches` : undefined;

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Searches"
        subtitle="What people and AI assistants ask BenefitX for. Email addresses and long numbers are removed before a search is stored."
        actions={
          <div className="flex rounded-lg border border-gray-200 bg-white p-0.5" role="group" aria-label="Period">
            {RANGES.map((r) => (
              <button
                key={r}
                type="button"
                onClick={() => setDays(r)}
                aria-pressed={days === r}
                className={`rounded-md px-3 py-1.5 text-sm font-medium ${days === r ? 'bg-blue-600 text-white' : 'text-gray-600 hover:bg-gray-50'}`}
              >
                {r} days
              </button>
            ))}
          </div>
        }
      />
      {error && <Notice kind="error">{error}</Notice>}
      {!data && !error ? (
        <p className="text-sm text-gray-500">Loading…</p>
      ) : data && (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label="Searches" value={n(t?.searches)} sub={`${n(t?.visitors)} people`} />
            <Stat label="Found nothing" value={n(t?.zero_results)} sub="Demand you cannot serve yet" />
            <Stat label="Via AI assistants" value={n(t?.from_ai)} sub={`${n(t?.from_site)} on the site · ${n(t?.from_api)} via the feed`} />
            <Stat label="Led to Unlock" value={n(t?.led_to_unlock)} sub={rate} />
          </div>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Searches that found nothing</h3>
              <p className="text-xs text-gray-500">Brands, employers and categories people want that BenefitX does not have yet.</p>
            </div>
            {data.gaps.length === 0
              ? <EmptyState title="No unmet searches" body="Every search in this period found at least one offer, or nobody has searched yet." />
              : <Rows rows={data.gaps} gaps />}
          </Card>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Top searches</h3>
              <p className="text-xs text-gray-500">"Led to Unlock" counts searches where the same anonymous visitor pressed Unlock within a day. AI-assistant searches cannot be linked to an unlock.</p>
            </div>
            {data.top.length === 0
              ? <EmptyState title="No searches yet" body="This fills up as people use the Ask box on BenefitX and as AI assistants look up offers." />
              : <Rows rows={data.top} />}
          </Card>
        </>
      )}
    </BenefitxLayout>
  );
}
