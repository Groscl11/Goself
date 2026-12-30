import { useCallback, useEffect, useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { formatDate } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Notice, inputClass, labelClass, tdClass, thClass } from './ui';
import {
  SOURCE_LABEL, fetchGcHistory, fetchGcHistoryBrands, priceOf1000, setGcHistoryExcluded,
  type GcHistoryBrand, type GcHistoryRow, type HistorySource,
} from './gcHistoryApi';

// Gift card price history: every rate the checking agent or the team recorded, one per brand, platform and day.
// The public site charts it and answers "is now a good time to buy?" from it, so a wrong row can be left out here.

const WINDOWS = [30, 90, 180] as const;
const SOURCE_TONE: Record<HistorySource, 'blue' | 'green' | 'gray' | 'amber' | 'teal'> = {
  agent: 'blue', team: 'green', system: 'gray', backfill: 'teal', sample: 'amber',
};
const SERIES = ['#2563eb', '#ea580c', '#059669', '#7c3aed', '#db2777', '#15803d'];
const DASH = ['', '6 3', '2 3', '8 3 2 3', '4 2', '1 3'];
const rupees = (n: number) => `₹${n.toLocaleString('en-IN')}`;
const pct = (n: number) => `${Number(n.toFixed(2))}%`;

/** A small stepped chart of the price of a ₹1,000 card on each platform. Lower is cheaper. */
function MiniChart({ rows, days }: { rows: GcHistoryRow[]; days: number }) {
  const shown = rows.filter((r) => !r.excluded);
  const platforms = [...new Set(shown.map((r) => r.platform))].sort().slice(0, SERIES.length);
  if (!shown.length) return null;
  const W = 720, H = 180, L = 56, R = 10, T = 10, B = 24;
  const prices = shown.map((r) => priceOf1000(r.net_pct));
  const lo = Math.floor((Math.min(...prices) - 5) / 10) * 10, hi = Math.ceil((Math.max(...prices) + 5) / 10) * 10;
  const t1 = Date.now(), t0 = t1 - days * 86400000;
  const x = (d: string) => L + ((Math.max(new Date(`${d}T12:00:00Z`).getTime(), t0) - t0) / (t1 - t0)) * (W - L - R);
  const y = (v: number) => T + ((hi - v) / Math.max(hi - lo, 1)) * (H - T - B);
  return (
    <figure className="mt-4">
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full h-auto" role="img" aria-label={`Price of a ₹1,000 card on ${platforms.join(', ')} over the last ${days} days. The table below has the same numbers.`}>
        {[lo, (lo + hi) / 2, hi].map((v) => (
          <g key={v}>
            <line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke="#e5e7eb" />
            <text x={L - 6} y={y(v)} dy="0.32em" textAnchor="end" fontSize="11" fill="#6b7280">{rupees(Math.round(v))}</text>
          </g>
        ))}
        <text x={L} y={H - 6} fontSize="11" fill="#6b7280">{formatDate(new Date(t0).toISOString())}</text>
        <text x={W - R} y={H - 6} fontSize="11" fill="#6b7280" textAnchor="end">Today</text>
        {platforms.map((p, i) => {
          const pts = shown.filter((r) => r.platform === p).sort((a, b) => a.day.localeCompare(b.day));
          const d = pts.map((r, j) => `${j ? 'L' : 'M'}${x(r.day).toFixed(1)},${y(priceOf1000(r.net_pct)).toFixed(1)}H${x(pts[j + 1]?.day ?? r.day).toFixed(1)}`).join('');
          return <path key={p} d={d} fill="none" stroke={SERIES[i]} strokeWidth={2} strokeDasharray={DASH[i] || undefined} />;
        })}
      </svg>
      <figcaption className="mt-1 flex flex-wrap gap-x-4 gap-y-1 text-xs text-gray-600">
        {platforms.map((p, i) => (
          <span key={p} className="inline-flex items-center gap-1.5">
            <svg width="22" height="8" aria-hidden="true"><line x1="1" x2="21" y1="4" y2="4" stroke={SERIES[i]} strokeWidth="2" strokeDasharray={DASH[i] || undefined} /></svg>
            {p}
          </span>
        ))}
        <span className="text-gray-400">Price of a ₹1,000 card. Lower is cheaper. Rows left out are not drawn.</span>
      </figcaption>
    </figure>
  );
}

/** One brand's price history: chart, the lowest price, and every recorded row with a ⋯ menu. Used on its own screen and in the Gift cards screen. */
export function GcHistoryView({ brandId, brandName }: { brandId: string; brandName: string }) {
  const [days, setDays] = useState<number>(90);
  const [rows, setRows] = useState<GcHistoryRow[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [platform, setPlatform] = useState('');
  const [changesOnly, setChangesOnly] = useState(true);

  const load = useCallback(async () => {
    setError('');
    try { setRows(await fetchGcHistory(brandId, days)); } catch (e) { setError((e as Error).message); }
    setLoaded(true);
  }, [brandId, days]);
  useEffect(() => { setLoaded(false); void load(); }, [load]);

  const toggle = async (r: GcHistoryRow) => {
    setError(''); setSuccess('');
    try {
      await setGcHistoryExcluded(r.id, !r.excluded);
      setSuccess(r.excluded ? `${r.platform}, ${formatDate(r.day)} is back in the public history.` : `${r.platform}, ${formatDate(r.day)} is left out of the public history. It is kept here.`);
      await load();
    } catch (e) { setError((e as Error).message); }
  };

  const platforms = useMemo(() => [...new Set(rows.map((r) => r.platform))].sort(), [rows]);
  const visible = rows.filter((r) => !r.excluded);
  const low = visible.reduce<GcHistoryRow | null>((best, r) => (!best || r.net_pct > best.net_pct ? r : best), null);
  const sources = visible.reduce<Partial<Record<HistorySource, number>>>((m, r) => ({ ...m, [r.source]: (m[r.source] || 0) + 1 }), {});
  // Newest first; a row "changed" when its price or condition differs from the same platform's previous day on record.
  const table = useMemo(() => {
    const prev = new Map<string, GcHistoryRow>();
    const changed = new Set<number>();
    for (const r of [...rows].sort((a, b) => a.day.localeCompare(b.day))) {
      const p = prev.get(r.platform_id);
      if (!p || p.net_pct !== r.net_pct || p.condition !== r.condition || r.excluded) changed.add(r.id);
      if (!r.excluded) prev.set(r.platform_id, r);
    }
    const newest = new Map<string, number>();
    for (const r of rows) if (!newest.has(r.platform_id)) newest.set(r.platform_id, r.id);
    return rows.filter((r) => (!platform || r.platform === platform) && (!changesOnly || changed.has(r.id) || newest.get(r.platform_id) === r.id));
  }, [rows, platform, changesOnly]);

  return (
    <div>
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      <div className="flex flex-wrap items-center gap-2">
        {WINDOWS.map((w) => (
          <button key={w} type="button" onClick={() => setDays(w)} aria-pressed={days === w}
            className={`rounded-full px-3 py-1 text-xs font-medium ${days === w ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            Last {w} days
          </button>
        ))}
        <span className="mx-1 h-4 w-px bg-gray-200" aria-hidden="true" />
        {(Object.keys(sources) as HistorySource[]).map((s) => <Chip key={s} tone={SOURCE_TONE[s]}>{SOURCE_LABEL[s]}: {sources[s]}</Chip>)}
        {rows.some((r) => r.excluded) && <Chip tone="red">Left out: {rows.filter((r) => r.excluded).length}</Chip>}
        {low && <Chip tone="green" title={low.condition ? `Condition: ${low.condition}` : undefined}>Lowest: {rupees(priceOf1000(low.net_pct))} on {low.platform}, {formatDate(low.day)}{low.condition ? ' · with a condition' : ''}</Chip>}
      </div>

      {!loaded ? <p className="mt-4 text-sm text-gray-500">Loading…</p> : rows.length === 0 ? (
        <EmptyState title={`No price history for ${brandName} in the last ${days} days`} body="A row is recorded each time the agent or the team checks or changes one of this brand's rates." />
      ) : (
        <>
          <MiniChart rows={rows} days={days} />
          <div className="mt-4 flex flex-wrap items-end gap-3">
            <div>
              <label className={labelClass} htmlFor="gch-platform">Platform</label>
              <select id="gch-platform" className={inputClass} value={platform} onChange={(e) => setPlatform(e.target.value)}>
                <option value="">All platforms</option>
                {platforms.map((p) => <option key={p} value={p}>{p}</option>)}
              </select>
            </div>
            <label className="flex items-center gap-2 pb-2 text-sm text-gray-700">
              <input type="checkbox" checked={changesOnly} onChange={(e) => setChangesOnly(e.target.checked)} />
              Only price changes and the latest row
            </label>
            <span className="pb-2 text-xs text-gray-500">{table.length} of {rows.length} rows</span>
          </div>
          <div className="mt-3 overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-100">
              <thead><tr>
                <th className={thClass}>Day</th><th className={thClass}>Platform</th><th className={thClass}>₹1,000 card</th>
                <th className={thClass}>Discount</th><th className={thClass}>Fee</th><th className={thClass}>Condition</th>
                <th className={thClass}>Recorded by</th><th className={thClass}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {table.map((r) => (
                  <tr key={r.id} className={r.excluded ? 'bg-gray-50 text-gray-400' : undefined}>
                    <td className={tdClass}>{formatDate(r.day)}{r.checked_on !== r.day && <div className="text-xs text-gray-400">Checked {formatDate(r.checked_on)}</div>}</td>
                    <td className={tdClass}>{r.platform}</td>
                    <td className={`${tdClass} font-semibold`}>{rupees(priceOf1000(r.net_pct))}</td>
                    <td className={tdClass}>{pct(r.discount_pct)}</td>
                    <td className={tdClass}>{r.fee_pct ? pct(r.fee_pct) : '—'}</td>
                    <td className={tdClass}>{r.condition || <span className="text-gray-400">None</span>}</td>
                    <td className={tdClass}>
                      <div className="flex flex-wrap gap-1">
                        <Chip tone={SOURCE_TONE[r.source]}>{SOURCE_LABEL[r.source]}</Chip>
                        {r.excluded && <Chip tone="red" title="Not shown on the site or to AI assistants, and not used for the lowest price.">Left out</Chip>}
                      </div>
                    </td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${r.platform}, ${formatDate(r.day)}`} items={[
                        r.excluded
                          ? { label: 'Show in the public history again', onSelect: () => void toggle(r) }
                          : { label: 'Leave out of the public history', hint: 'For a wrong reading. The row is kept here and the change is logged.', onSelect: () => void toggle(r) },
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}

/** Screen: pick a gift card brand and see its price history. ?brand=<id> opens one directly. */
export function BenefitxGcHistory() {
  const [params, setParams] = useSearchParams();
  const [brands, setBrands] = useState<GcHistoryBrand[]>([]);
  const [error, setError] = useState('');
  useEffect(() => { fetchGcHistoryBrands().then(setBrands, (e: Error) => setError(e.message)); }, []);
  const brandId = params.get('brand') || brands[0]?.id || '';
  const brand = brands.find((b) => b.id === brandId);

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Gift card price history"
        subtitle="Every rate the checking agent or the team recorded, one per brand, platform and day. The site charts it, shows the lowest price in 90 days and answers whether now is a good time to buy, from these rows only."
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      <Card padding="md">
        {brands.length === 0 ? (!error && <EmptyState title="No gift card brands yet" body="Add brands and rates on the Gift cards screen. History starts with the first rate." />) : (
          <>
            <div className="mb-4 flex flex-wrap items-end gap-3">
              <div className="min-w-[240px]">
                <label className={labelClass} htmlFor="gch-brand">Brand</label>
                <select id="gch-brand" className={inputClass} value={brandId} onChange={(e) => setParams({ brand: e.target.value })}>
                  {brands.map((b) => <option key={b.id} value={b.id}>{b.name}{b.is_active ? '' : ' (hidden)'}</option>)}
                </select>
              </div>
              {brand && <Chip>/gift-cards/{brand.slug}</Chip>}
            </div>
            {brand && <GcHistoryView key={brand.id} brandId={brand.id} brandName={brand.name} />}
          </>
        )}
      </Card>
    </BenefitxLayout>
  );
}
