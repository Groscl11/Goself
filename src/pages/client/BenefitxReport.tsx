import { useEffect, useState } from 'react';
import { Card } from '../../components/ui/Card';
import { supabase } from '../../lib/supabase';
import { formatDate } from '../admin/benefitx/benefitxApi';
import { Chip, Notice, tdClass, thClass } from '../admin/benefitx/ui';

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

type Totals = { offer_views: number; brand_page_views: number; ai_visits: number; unlock_clicks: number; codes_shown: number; claims: number; worked_yes: number; worked_no: number; saved_now: number };
interface ListingRow { listing_id: string; title: string; status: string; views: number; ai_visits: number; unlock_clicks: number; codes_shown: number; claims: number; worked_yes: number; worked_no: number; featured: { starts_on: string; ends_on: string }[] | null }
interface Report { days: number; since: string; totals: Totals; ai_by_assistant: Record<string, number>; by_day: { day: string; views: number; claims: number }[]; listings: ListingRow[] }

const n = (v: number) => v.toLocaleString('en-IN');
const pct = (a: number, b: number) => (b > 0 ? `${Math.round((a / b) * 100)}%` : '–');
const today = () => new Date(Date.now() + 5.5 * 3600e3).toISOString().slice(0, 10);

function Stat({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return <Card><p className="text-xs text-gray-500">{label}</p><p className="mt-1 text-xl font-bold text-gray-900">{value}</p>{sub && <p className="mt-0.5 text-xs text-gray-500">{sub}</p>}</Card>;
}

/** Performance of a brand's or store's own BenefitX listings. Totals only: never who viewed or claimed. */
export function BenefitxReport({ kind, onAskFeature }: { kind: 'brand' | 'store'; onAskFeature: (listingId: string, title: string) => void }) {
  const [days, setDays] = useState(30);
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    setR(null); setError('');
    db.rpc(`benefitx_${kind}_report`, { p_days: days }).then(({ data, error: e }: { data: Report; error: { message: string } | null }) => {
      if (e) setError(e.message); else setR(data);
    });
  }, [kind, days]);

  const t = r?.totals;
  const max = Math.max(1, ...(r?.by_day || []).map((d) => d.views));
  const dayFmt = (d: string) => new Date(d + 'T00:00:00+05:30').toLocaleDateString('en-IN', { day: 'numeric', month: 'short', timeZone: 'Asia/Kolkata' });
  const isFeatured = (l: ListingRow) => (l.featured || []).find((f) => f.starts_on <= today() && f.ends_on >= today());

  return (
    <section className="mt-6" aria-labelledby="bx-report">
      <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
        <div>
          <h3 id="bx-report" className="text-sm font-semibold text-gray-900">How your offers are doing</h3>
          <p className="text-xs text-gray-500">Views, unlocks and claims on BenefitX. Totals only; BenefitX never shares who viewed or claimed.</p>
        </div>
        <div className="flex gap-1">
          {[7, 30, 90].map((d) => (
            <button key={d} type="button" aria-pressed={days === d} onClick={() => setDays(d)}
              className={`rounded-full px-3 py-1.5 text-xs font-semibold ${days === d ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>{d} days</button>
          ))}
        </div>
      </div>
      {error && <Notice kind="error">{error}</Notice>}
      {!r || !t ? (!error && <p className="py-6 text-sm text-gray-500">Loading…</p>) : (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-5">
            <Stat label="Page views" value={n(t.offer_views + t.brand_page_views)} sub={kind === 'brand' ? `${n(t.offer_views)} offer pages · ${n(t.brand_page_views)} brand page` : 'Offer pages'} />
            <Stat label="Visits by AI assistants and bots" value={n(t.ai_visits)} sub={Object.entries(r.ai_by_assistant).map(([k, v]) => `${k} ${v}`).join(' · ') || 'None yet'} />
            <Stat label="Unlock clicks" value={n(t.unlock_clicks + t.codes_shown)} sub={`${n(t.codes_shown)} public codes shown`} />
            <Stat label="Codes claimed" value={n(t.claims)} sub={`${pct(t.claims, t.offer_views)} of offer page views`} />
            <Stat label='"Did it work?"' value={t.worked_yes + t.worked_no ? `${pct(t.worked_yes, t.worked_yes + t.worked_no)} yes` : '–'} sub={`${n(t.worked_yes)} yes · ${n(t.worked_no)} no · ${n(t.saved_now)} saved for later`} />
          </div>

          <Card className="mt-3">
            <p className="mb-2 text-xs font-semibold text-gray-600">Views (bars) and claims per day, since {formatDate(r.since)}</p>
            <div className="flex h-28 items-end gap-[2px]" role="img" aria-label={`Daily views over ${r.days} days, highest ${max}`}>
              {r.by_day.map((d) => (
                <div key={d.day} className="relative flex-1" title={`${dayFmt(d.day)}: ${d.views} views, ${d.claims} claims`}>
                  <div className="rounded-t bg-blue-500/80" style={{ height: `${(d.views / max) * 100}%`, minHeight: d.views ? 2 : 0 }} />
                  {d.claims > 0 && <div className="absolute -top-2 left-1/2 h-1.5 w-1.5 -translate-x-1/2 rounded-full bg-teal-600" />}
                </div>
              ))}
            </div>
            <div className="mt-1 flex justify-between text-[10px] text-gray-400"><span>{dayFmt(r.by_day[0]?.day || r.since)}</span><span>Today</span></div>
          </Card>

          <Card padding="none" className="mt-3">
            {r.listings.length === 0 ? <p className="px-5 py-6 text-sm text-gray-500">Nothing sent to BenefitX yet.</p> : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50"><tr>
                    <th className={thClass}>Offer</th>
                    <th className={`${thClass} text-right`}>Views</th><th className={`${thClass} text-right`}>AI / bots</th>
                    <th className={`${thClass} text-right`}>Unlock clicks</th><th className={`${thClass} text-right`}>Claimed</th>
                    <th className={`${thClass} text-right`}>Worked</th><th className={thClass}>Featured</th>
                  </tr></thead>
                  <tbody className="divide-y divide-gray-100">
                    {r.listings.map((l) => {
                      const f = isFeatured(l);
                      return (
                        <tr key={l.listing_id}>
                          <td className={tdClass}><p className="font-medium text-gray-900">{l.title}</p><p className="text-xs text-gray-500">{l.status === 'live' ? 'Live' : l.status}</p></td>
                          <td className={`${tdClass} text-right`}>{n(l.views)}</td>
                          <td className={`${tdClass} text-right`}>{n(l.ai_visits)}</td>
                          <td className={`${tdClass} text-right`}>{n(l.unlock_clicks + l.codes_shown)}</td>
                          <td className={`${tdClass} text-right`}>{n(l.claims)}</td>
                          <td className={`${tdClass} text-right`}>{l.worked_yes + l.worked_no ? `${l.worked_yes}/${l.worked_yes + l.worked_no}` : '–'}</td>
                          <td className={tdClass}>
                            {f ? <Chip tone="amber" title="Shown first and labelled Sponsored">Featured until {formatDate(f.ends_on)}</Chip>
                              : l.status === 'live' ? <button type="button" className="text-xs font-medium text-blue-700 hover:underline" onClick={() => onAskFeature(l.listing_id, l.title)}>Ask to feature</button>
                              : <span className="text-xs text-gray-400">–</span>}
                            {(l.featured || []).filter((x) => x !== f).slice(0, 2).map((x) => <p key={x.starts_on} className="mt-1 text-[11px] text-gray-500">Featured {formatDate(x.starts_on)} – {formatDate(x.ends_on)}</p>)}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </Card>
          <p className="mt-2 text-xs text-gray-500">Featured offers are shown first on BenefitX and always labelled "Sponsored", including to AI assistants.</p>
        </>
      )}
    </section>
  );
}
