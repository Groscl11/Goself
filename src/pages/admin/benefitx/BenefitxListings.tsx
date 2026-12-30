import { useCallback, useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { Plus, Search, ShieldCheck, AlertTriangle } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { DashboardLayout } from '../../../components/layouts/DashboardLayout';
import { adminMenuItems } from '../adminMenuItems';
import {
  addListings, deletePlacement, fetchAgentChecks, fetchPlacements, savePlacement, fetchCodeStats, fetchEmployers, fetchFeedbackReport, fetchListings, fetchPublicReport, fetchUnlistedOffers, removeListing, switchOfferOn, updateListing,
  formatDate, daysSince, isCheckFresh, todayIST,
  AGENT_OUTCOME_LABEL, CATEGORIES, CATEGORY_LABEL, CHECK_WINDOW_DAYS, FEEDBACK_REASON_LABEL, STATUS_LABEL,
  type AgentCheck, type AgentOutcome, type Audience, type Category, type CodeStats, type Employer, type FeedbackReport, type Listing, type PublicReport, type ListingStatus, type OfferLite, type Placement,
} from './benefitxApi';
import {
  BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, StatusBadge, inputClass, labelClass, tdClass, thClass,
  type KebabItem,
} from './ui';

type Filter = 'all' | ListingStatus;

const AGENT_TONE: Record<AgentOutcome, 'green' | 'red' | 'amber'> = {
  passed: 'green', flagged: 'red', unreachable: 'amber', partial: 'amber',
};

function formatDateTime(value: string): string {
  return new Date(value).toLocaleString('en-IN', { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' });
}
const FILTERS: Filter[] = ['all', 'submitted', 'approved', 'live', 'paused', 'rejected'];

const AUDIENCE_LABEL: Record<Audience, string> = {
  all_verified: 'All verified employees',
  selected_employers: 'Selected employers',
  public: 'Everyone (public offer)',
  students: 'Verified students (college email)',
};

function offerTypeLabel(o: OfferLite | null): string {
  if (!o) return 'Offer removed';
  if (o.offer_type === 'marketplace_offer') return 'Marketplace offer';
  if (o.offer_type === 'partner_voucher') return 'Partner voucher';
  if (o.offer_type === 'store_discount') return 'Store discount';
  return 'Offer';
}

/** Why this listing cannot go live right now, or null if it can. Mirrors the database rule. */
function liveBlocker(l: Listing, codes: CodeStats | undefined): string | null {
  if (!l.offer) return 'The offer no longer exists';
  if (l.status !== 'approved' && l.status !== 'paused') return 'Approve it first';
  if (!isCheckFresh(l.verified_on)) return `Needs a check in the last ${CHECK_WINDOW_DAYS} days`;
  if (l.offer.status !== 'active') return 'Offer is not active in RewardHub';
  if (l.offer.valid_until && new Date(l.offer.valid_until) <= new Date()) return 'Offer has expired';
  if (l.audience === 'selected_employers' && l.employer_ids.length === 0) return 'Pick at least one employer';
  if (l.offer.coupon_type === 'unique' && (codes?.available ?? 0) === 0) return 'No unused codes left';
  return null;
}

export function BenefitxListings() {
  const [listings, setListings] = useState<Listing[]>([]);
  const [employers, setEmployers] = useState<Employer[]>([]);
  const [codes, setCodes] = useState<Map<string, CodeStats>>(new Map());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [query, setQuery] = useState('');
  const [busyId, setBusyId] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [editing, setEditing] = useState<Listing | null>(null);
  const [rejecting, setRejecting] = useState<Listing | null>(null);
  const [history, setHistory] = useState<Listing | null>(null);
  const [feedback, setFeedback] = useState<FeedbackReport | null>(null);
  const [pub, setPub] = useState<PublicReport | null>(null);
  const [said, setSaid] = useState<Listing | null>(null);
  const [placements, setPlacements] = useState<Placement[]>([]);
  const [featuring, setFeaturing] = useState<Listing | null>(null);

  const load = useCallback(async () => {
    try {
      const [l, e, c, f, p] = await Promise.all([fetchListings(), fetchEmployers(), fetchCodeStats(), fetchFeedbackReport(), fetchPublicReport(30)]);
      setPlacements(await fetchPlacements().catch(() => []));
      setFeedback(f);
      setPub(p);
      setListings(l);
      setEmployers(e);
      setCodes(c);
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const employerName = useMemo(() => new Map(employers.map((e) => [e.id, e.name])), [employers]);

  const counts = useMemo(() => {
    const c: Record<Filter, number> = { all: listings.length, submitted: 0, approved: 0, live: 0, paused: 0, rejected: 0 };
    listings.forEach((l) => { c[l.status] += 1; });
    return c;
  }, [listings]);

  const visible = useMemo(() => {
    const q = query.trim().toLowerCase();
    return listings.filter((l) => {
      if (filter !== 'all' && l.status !== filter) return false;
      if (!q) return true;
      return [l.offer?.title, l.offer?.ownerName, CATEGORY_LABEL[l.category]].some((v) => v?.toLowerCase().includes(q));
    });
  }, [listings, filter, query]);

  const run = async (l: Listing, done: string, work: () => Promise<void>) => {
    setBusyId(l.id);
    setError('');
    setSuccess('');
    try {
      await work();
      await load();
      setSuccess(done);
    } catch (err) {
      setError(`${l.offer?.title || 'Listing'}: ${(err as Error).message}`);
    } finally {
      setBusyId(null);
    }
  };

  const actionsFor = (l: Listing): KebabItem[] => {
    const blocker = liveBlocker(l, codes.get(l.offer_id));
    const title = l.offer?.title || 'Listing';
    const items: KebabItem[] = [];
    if (feedback?.by_listing[l.id]) items.push({ label: 'What people said…', onSelect: () => setSaid(l) });
    if (l.status === 'submitted') {
      items.push({ label: 'Approve', onSelect: () => run(l, `${title} approved.`, () => updateListing(l.id, { status: 'approved' })) });
      items.push({ label: 'Reject…', danger: true, onSelect: () => setRejecting(l) });
    }
    if (l.offer && l.status !== 'rejected' && ['pending', 'draft', 'inactive'].includes(l.offer.status ?? '')) {
      items.push({ label: 'Switch the offer on', onSelect: () => run(l, `${title} is switched on.`, () => switchOfferOn(l.id)) });
    }
    if (l.status !== 'submitted' && l.status !== 'rejected') {
      items.push({
        label: 'Mark checked today',
        onSelect: () => run(l, `${title} marked as checked today.`, () => updateListing(l.id, { verified_on: todayIST() })),
      });
    }
    if (l.status === 'approved' || l.status === 'paused') {
      items.push({
        label: 'Make live',
        disabled: !!blocker,
        hint: blocker || undefined,
        onSelect: () => run(l, `${title} is live on BenefitX.`, () => updateListing(l.id, { status: 'live' })),
      });
    }
    if (l.status === 'live') {
      items.push({ label: 'Pause', onSelect: () => run(l, `${title} paused.`, () => updateListing(l.id, { status: 'paused' })) });
    }
    if (l.status !== 'rejected') items.push({ label: 'Edit who can unlock…', onSelect: () => setEditing(l) });
    if (l.status === 'live' || l.status === 'approved') items.push({ label: 'Feature (Sponsored)…', onSelect: () => setFeaturing(l) });
    if (l.agent) items.push({ label: 'Agent check history…', onSelect: () => setHistory(l) });
    if (l.status === 'approved') items.push({ label: 'Reject…', danger: true, onSelect: () => setRejecting(l) });
    if (l.status === 'rejected') {
      items.push({ label: 'Move back to Ready', onSelect: () => run(l, `${title} moved back to Ready.`, () => updateListing(l.id, { status: 'approved' })) });
    }
    if (l.status !== 'live') {
      items.push({
        label: 'Remove from BenefitX',
        danger: true,
        onSelect: () => {
          if (window.confirm(`Remove "${title}" from BenefitX? The offer itself stays in RewardHub.`)) {
            run(l, `${title} removed from BenefitX.`, () => removeListing(l.id));
          }
        },
      });
    }
    return items;
  };

  return (
    <DashboardLayout menuItems={adminMenuItems} title="BenefitX">
      <BenefitxHeader
        title="Listings"
        subtitle="RewardHub offers shown on BenefitX. Nothing goes live until it has been checked."
        actions={<Button size="sm" onClick={() => setAdding(true)}><Plus className="w-4 h-4 mr-1.5" />Add offers</Button>}
      />

      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-3 flex flex-wrap items-center gap-2">
        <div className="flex flex-wrap gap-1" role="tablist" aria-label="Filter by status">
          {FILTERS.map((f) => (
            <button
              key={f}
              role="tab"
              aria-selected={filter === f}
              onClick={() => setFilter(f)}
              className={`rounded-full px-3 py-1 text-xs font-medium transition-colors ${
                filter === f ? 'bg-blue-600 text-white' : 'bg-white text-gray-600 border border-gray-200 hover:bg-gray-50'
              }`}
            >
              {f === 'all' ? 'All' : STATUS_LABEL[f]} <span className="opacity-70">{counts[f]}</span>
            </button>
          ))}
        </div>
        <div className="relative ml-auto w-full sm:w-64">
          <Search className="pointer-events-none absolute left-2.5 top-2.5 h-4 w-4 text-gray-400" />
          <input
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Search offer or store"
            aria-label="Search listings"
            className={`${inputClass} pl-8`}
          />
        </div>
      </div>

      <Card padding="none">
        {loading ? (
          <p className="px-6 py-10 text-center text-sm text-gray-500">Loading listings…</p>
        ) : listings.length === 0 ? (
          <EmptyState
            title="No offers on BenefitX yet"
            body="Pick offers that already exist in RewardHub, choose which employers can unlock them, check them, then make them live."
            action={<Button size="sm" onClick={() => setAdding(true)}><Plus className="w-4 h-4 mr-1.5" />Add offers</Button>}
          />
        ) : visible.length === 0 ? (
          <EmptyState title="Nothing matches" body="Try a different status or search." />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50">
                <tr>
                  <th className={thClass}>Offer</th>
                  <th className={thClass}>Who can unlock</th>
                  <th className={thClass}>Checked</th>
                  <th className={thClass}>Codes</th>
                  <th className={thClass}>Status</th>
                  <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {visible.map((l) => {
                  const stat = codes.get(l.offer_id);
                  const shared = l.offer?.coupon_type === 'generic';
                  const age = daysSince(l.verified_on);
                  const fresh = isCheckFresh(l.verified_on);
                  const expired = !!l.offer?.valid_until && new Date(l.offer.valid_until) <= new Date();
                  return (
                    <tr key={l.id} className={busyId === l.id ? 'opacity-50' : ''}>
                      <td className={`${tdClass} min-w-[16rem]`}>
                        <p className="font-semibold text-gray-900">{l.offer?.title || 'Offer removed from RewardHub'}</p>
                        <div className="mt-1 flex flex-wrap gap-1">
                          {l.offer?.ownerName && <Chip tone="teal">{l.offer.ownerName}</Chip>}
                          <Chip>{offerTypeLabel(l.offer)}</Chip>
                          <Chip>{CATEGORY_LABEL[l.category]}</Chip>
                          {l.source !== 'admin' && <Chip tone="blue">Submitted by {l.source}</Chip>}
                          {l.offer && l.offer.status !== 'active' && (l.offer.status === 'pending' || l.offer.status === 'draft'
                            ? <Chip tone="amber" title="The owner created this offer and it has not been switched on yet. Use the menu to switch it on.">Offer waiting to be switched on</Chip>
                            : <Chip tone="red">Offer {l.offer.status}</Chip>)}
                          {expired && <Chip tone="red">Expired {formatDate(l.offer!.valid_until)}</Chip>}
                          {(() => {
                            const t = todayIST();
                            const now = placements.find((p) => p.listing_id === l.id && p.starts_on <= t && p.ends_on >= t);
                            const next = placements.filter((p) => p.listing_id === l.id && p.starts_on > t).sort((a, b) => a.starts_on.localeCompare(b.starts_on))[0];
                            return now ? <Chip tone="amber" title="Shown first and labelled Sponsored">Featured until {formatDate(now.ends_on)}</Chip>
                              : next ? <Chip tone="amber">Featured from {formatDate(next.starts_on)}</Chip> : null;
                          })()}
                        </div>
                        {(l.status === 'rejected' || l.status === 'paused') && l.review_note && (
                          <p className="mt-1 text-xs text-red-700">{l.status === 'rejected' ? `Reason: ${l.review_note}` : l.review_note}</p>
                        )}
                      </td>
                      <td className={tdClass}>
                        <div className="flex max-w-xs flex-wrap gap-1">
                          {l.audience === 'all_verified' && <Chip tone="blue">All verified employees</Chip>}
                          {l.audience === 'public' && <Chip>Everyone</Chip>}
                          {l.audience === 'students' && <Chip tone="teal">Students</Chip>}
                          {l.audience === 'selected_employers' &&
                            (l.employer_ids.length === 0 ? (
                              <Chip tone="amber">No employer picked</Chip>
                            ) : (
                              l.employer_ids.map((id) => <Chip key={id} tone="blue">{employerName.get(id) || 'Unknown'}</Chip>)
                            ))}
                        </div>
                      </td>
                      <td className={tdClass}>
                        {l.verified_on ? (
                          <>
                            <span className={`inline-flex items-center gap-1 ${fresh ? 'text-gray-900' : 'text-amber-700'}`}>
                              {fresh ? <ShieldCheck className="h-3.5 w-3.5 text-green-600" /> : <AlertTriangle className="h-3.5 w-3.5" />}
                              {formatDate(l.verified_on)}
                            </span>
                            <p className="text-xs text-gray-500">
                              {l.verified_by === 'agent' ? 'by agent' : `by ${(l.verified_by || 'team').split('@')[0]}`}
                              {!fresh && age !== null && ` · ${age} days ago`}
                            </p>
                          </>
                        ) : (
                          <Chip tone="amber">Not checked</Chip>
                        )}
                        {(() => {
                          const f = feedback?.by_listing[l.id];
                          const saves = feedback?.saves[l.id] ?? 0;
                          const shown = l.audience === 'public' ? (pub?.reveals[l.id] ?? 0) : 0;
                          if (!f && !saves && !shown) return null;
                          return (
                            <div className="mt-1.5 flex max-w-[15rem] flex-wrap gap-1">
                              {f && f.worked_30d + f.failed_30d > 0 && (
                                <Chip tone={f.failed_7d >= 2 && f.failed_7d > f.worked_30d ? 'red' : f.failed_30d > f.worked_30d ? 'amber' : 'green'} title="What people who claimed it said in the last 30 days">
                                  {f.worked_30d} worked · {f.failed_30d} didn't
                                </Chip>
                              )}
                              {saves > 0 && <Chip title="Employees who saved it for later">Saved by {saves}</Chip>}
                              {shown > 0 && <Chip tone="blue" title="Presses of Show code, last 30 days">Code shown {shown}×</Chip>}
                            </div>
                          );
                        })()}
                        {l.agent?.outcome && (
                          <div className="mt-1.5 max-w-[15rem]">
                            <Chip tone={AGENT_TONE[l.agent.outcome]} title={l.agent.checked_at ? `Checked ${formatDateTime(l.agent.checked_at)}` : undefined}>
                              {AGENT_OUTCOME_LABEL[l.agent.outcome]}
                            </Chip>
                            {l.agent.outcome !== 'passed' && l.agent.note && (
                              <p className="mt-1 whitespace-normal text-xs text-gray-600">{l.agent.note}</p>
                            )}
                          </div>
                        )}
                      </td>
                      <td className={tdClass}>
                        {shared ? (
                          <Chip
                            tone={l.audience === 'public' ? 'gray' : 'amber'}
                            title={l.audience === 'public' ? undefined : 'One code shared by everyone can be copied to public coupon sites.'}
                          >
                            {l.audience === 'public' ? 'Shared code' : 'Shared code · can leak'}
                          </Chip>
                        ) : (
                          <>
                            <span className={stat?.available ? 'text-gray-900' : 'text-red-700'}>
                              {stat?.available ?? 0} unused
                            </span>
                            <p className="text-xs text-gray-500">
                              of {stat?.total ?? 0} · {stat?.assigned ?? 0} given · {stat?.redeemed ?? 0} used
                            </p>
                          </>
                        )}
                      </td>
                      <td className={tdClass}>
                        <StatusBadge status={l.status} />
                        {l.status === 'live' && !fresh && <p className="mt-1 text-xs text-amber-700">Check overdue</p>}
                      </td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab items={actionsFor(l)} label={`Actions for ${l.offer?.title || 'listing'}`} />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {adding && (
        <AddOffersModal
          employers={employers}
          onClose={() => setAdding(false)}
          onAdded={async (n) => {
            setAdding(false);
            await load();
            setSuccess(`${n} offer${n === 1 ? '' : 's'} added as Ready. Check each one, then make it live.`);
          }}
        />
      )}
      {editing && (
        <EditListingModal
          listing={editing}
          employers={employers}
          onClose={() => setEditing(null)}
          onSaved={async () => {
            const title = editing.offer?.title || 'Listing';
            setEditing(null);
            await load();
            setSuccess(`${title} updated.`);
          }}
        />
      )}
      {featuring && (
        <FeatureModal
          listing={featuring}
          placements={placements.filter((p) => p.listing_id === featuring.id)}
          onClose={() => setFeaturing(null)}
          onChanged={async (msg) => { await load(); setSuccess(msg); }}
        />
      )}
      {history && <AgentHistoryModal listing={history} onClose={() => setHistory(null)} />}
      {said && feedback && <FeedbackModal listing={said} report={feedback} onClose={() => setSaid(null)} />}
      {rejecting && (
        <RejectModal
          listing={rejecting}
          onClose={() => setRejecting(null)}
          onRejected={async () => {
            const title = rejecting.offer?.title || 'Listing';
            setRejecting(null);
            await load();
            setSuccess(`${title} rejected.`);
          }}
        />
      )}
    </DashboardLayout>
  );
}

function AudienceFields({
  audience, setAudience, employerIds, setEmployerIds, employers,
}: {
  audience: Audience;
  setAudience: (a: Audience) => void;
  employerIds: string[];
  setEmployerIds: (ids: string[]) => void;
  employers: Employer[];
}) {
  const active = employers.filter((e) => e.is_active || employerIds.includes(e.id));
  const toggle = (id: string) =>
    setEmployerIds(employerIds.includes(id) ? employerIds.filter((x) => x !== id) : [...employerIds, id]);

  return (
    <fieldset>
      <legend className={labelClass}>Who can unlock</legend>
      <div className="space-y-1.5">
        {(Object.keys(AUDIENCE_LABEL) as Audience[]).map((a) => (
          <label key={a} className="flex items-center gap-2 text-sm text-gray-800">
            <input type="radio" name="audience" checked={audience === a} onChange={() => setAudience(a)} />
            {AUDIENCE_LABEL[a]}
          </label>
        ))}
      </div>
      {audience === 'selected_employers' && (
        <div className="mt-2 rounded-lg border border-gray-200 p-2">
          {active.length === 0 ? (
            <p className="text-sm text-gray-500">
              No employers yet. <Link className="text-blue-600 underline" to="/admin/benefitx/employers">Add employers</Link> first.
            </p>
          ) : (
            <div className="flex flex-wrap gap-1.5">
              {active.map((e) => {
                const on = employerIds.includes(e.id);
                return (
                  <button
                    key={e.id}
                    type="button"
                    aria-pressed={on}
                    onClick={() => toggle(e.id)}
                    className={`rounded-full border px-2.5 py-1 text-xs font-medium ${
                      on ? 'border-blue-600 bg-blue-600 text-white' : 'border-gray-300 bg-white text-gray-700 hover:bg-gray-50'
                    }`}
                  >
                    {e.name}
                  </button>
                );
              })}
            </div>
          )}
        </div>
      )}
    </fieldset>
  );
}

function AddOffersModal({
  employers, onClose, onAdded,
}: {
  employers: Employer[];
  onClose: () => void;
  onAdded: (count: number) => void;
}) {
  const [offers, setOffers] = useState<OfferLite[] | null>(null);
  const [picked, setPicked] = useState<string[]>([]);
  const [query, setQuery] = useState('');
  const [onlyUsable, setOnlyUsable] = useState(true);
  const [audience, setAudience] = useState<Audience>('all_verified');
  const [employerIds, setEmployerIds] = useState<string[]>([]);
  const [category, setCategory] = useState<Category>('shopping');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    fetchUnlistedOffers().then(setOffers).catch((e) => setError((e as Error).message));
  }, []);

  const usable = (o: OfferLite) => o.status === 'active' && !(o.valid_until && new Date(o.valid_until) <= new Date());

  const shown = useMemo(() => {
    const q = query.trim().toLowerCase();
    return (offers || []).filter((o) => {
      if (onlyUsable && !usable(o)) return false;
      if (!q) return true;
      return o.title.toLowerCase().includes(q) || (o.ownerName || '').toLowerCase().includes(q);
    });
  }, [offers, query, onlyUsable]);

  const save = async () => {
    setSaving(true);
    setError('');
    try {
      await addListings(picked, { audience, employer_ids: audience === 'selected_employers' ? employerIds : [], category });
      onAdded(picked.length);
    } catch (e) {
      setError((e as Error).message);
      setSaving(false);
    }
  };

  return (
    <Modal
      wide
      title="Add offers from RewardHub"
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button>
          <Button size="sm" onClick={save} isLoading={saving} disabled={picked.length === 0}>
            Add {picked.length || ''} offer{picked.length === 1 ? '' : 's'}
          </Button>
        </>
      }
    >
      {error && <Notice kind="error">{error}</Notice>}
      <div className="mb-3 flex flex-wrap items-center gap-3">
        <div className="relative flex-1 min-w-[12rem]">
          <Search className="pointer-events-none absolute left-2.5 top-2.5 h-4 w-4 text-gray-400" />
          <input value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Search offer or store" aria-label="Search offers" className={`${inputClass} pl-8`} />
        </div>
        <label className="flex items-center gap-2 text-sm text-gray-700">
          <input type="checkbox" checked={onlyUsable} onChange={(e) => setOnlyUsable(e.target.checked)} />
          Only active, unexpired
        </label>
      </div>

      <div className="max-h-64 overflow-y-auto rounded-lg border border-gray-200">
        {offers === null ? (
          <p className="px-4 py-6 text-center text-sm text-gray-500">Loading offers…</p>
        ) : shown.length === 0 ? (
          <p className="px-4 py-6 text-center text-sm text-gray-500">No offers to add.</p>
        ) : (
          <ul className="divide-y divide-gray-100">
            {shown.map((o) => {
              const on = picked.includes(o.id);
              return (
                <li key={o.id}>
                  <label className="flex cursor-pointer items-start gap-3 px-3 py-2 hover:bg-gray-50">
                    <input
                      type="checkbox"
                      className="mt-1"
                      checked={on}
                      onChange={() => setPicked(on ? picked.filter((x) => x !== o.id) : [...picked, o.id])}
                    />
                    <span className="min-w-0 flex-1">
                      <span className="block truncate text-sm font-medium text-gray-900">{o.title}</span>
                      <span className="mt-0.5 flex flex-wrap gap-1">
                        {o.ownerName && <Chip tone="teal">{o.ownerName}</Chip>}
                        <Chip>{offerTypeLabel(o)}</Chip>
                        <Chip tone={o.coupon_type === 'unique' ? 'green' : 'gray'}>
                          {o.coupon_type === 'unique' ? 'One-time codes' : 'Shared code'}
                        </Chip>
                        {o.marketplace_status === 'approved' && <Chip tone="blue">Marketplace approved</Chip>}
                        {!usable(o) && <Chip tone="red">{o.status !== 'active' ? `Offer ${o.status}` : 'Expired'}</Chip>}
                      </span>
                    </span>
                  </label>
                </li>
              );
            })}
          </ul>
        )}
      </div>

      <div className="mt-4 grid gap-4 sm:grid-cols-2">
        <AudienceFields
          audience={audience} setAudience={setAudience}
          employerIds={employerIds} setEmployerIds={setEmployerIds} employers={employers}
        />
        <div>
          <label className={labelClass} htmlFor="bx-add-category">BenefitX category</label>
          <select id="bx-add-category" value={category} onChange={(e) => setCategory(e.target.value as Category)} className={inputClass}>
            {CATEGORIES.map((c) => <option key={c} value={c}>{CATEGORY_LABEL[c]}</option>)}
          </select>
          <p className="mt-2 text-xs text-gray-500">Applied to every offer you add now. You can change each one afterwards.</p>
        </div>
      </div>
    </Modal>
  );
}

function EditListingModal({
  listing, employers, onClose, onSaved,
}: {
  listing: Listing;
  employers: Employer[];
  onClose: () => void;
  onSaved: () => void;
}) {
  const [audience, setAudience] = useState<Audience>(listing.audience);
  const [employerIds, setEmployerIds] = useState<string[]>(listing.employer_ids);
  const [category, setCategory] = useState<Category>(listing.category);
  const [comparison, setComparison] = useState(listing.public_comparison || '');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  const needsEmployer = audience === 'selected_employers' && employerIds.length === 0 && listing.status === 'live';

  const save = async () => {
    setSaving(true);
    setError('');
    try {
      await updateListing(listing.id, {
        audience,
        employer_ids: audience === 'selected_employers' ? employerIds : [],
        category,
        public_comparison: comparison.trim() || null,
      });
      onSaved();
    } catch (e) {
      setError((e as Error).message);
      setSaving(false);
    }
  };

  return (
    <Modal
      title={listing.offer?.title || 'Edit listing'}
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button>
          <Button size="sm" onClick={save} isLoading={saving} disabled={needsEmployer}>Save</Button>
        </>
      }
    >
      {error && <Notice kind="error">{error}</Notice>}
      <div className="space-y-4">
        <AudienceFields
          audience={audience} setAudience={setAudience}
          employerIds={employerIds} setEmployerIds={setEmployerIds} employers={employers}
        />
        {needsEmployer && <p className="text-xs text-amber-700">A live listing needs at least one employer.</p>}
        <div>
          <label className={labelClass} htmlFor="bx-edit-category">BenefitX category</label>
          <select id="bx-edit-category" value={category} onChange={(e) => setCategory(e.target.value as Category)} className={inputClass}>
            {CATEGORIES.map((c) => <option key={c} value={c}>{CATEGORY_LABEL[c]}</option>)}
          </select>
        </div>
        <div>
          <label className={labelClass} htmlFor="bx-edit-comparison">What everyone else gets (optional)</label>
          <input
            id="bx-edit-comparison"
            value={comparison}
            maxLength={160}
            onChange={(e) => setComparison(e.target.value)}
            placeholder="e.g. 10% off on the brand's own site"
            className={inputClass}
          />
          <p className="mt-1 text-xs text-gray-500">Shown next to the employee offer so the difference is clear.</p>
        </div>
      </div>
    </Modal>
  );
}

function RejectModal({ listing, onClose, onRejected }: { listing: Listing; onClose: () => void; onRejected: () => void }) {
  const [reason, setReason] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  const save = async () => {
    setSaving(true);
    setError('');
    try {
      await updateListing(listing.id, { status: 'rejected', review_note: reason.trim() });
      onRejected();
    } catch (e) {
      setError((e as Error).message);
      setSaving(false);
    }
  };

  return (
    <Modal
      title={`Reject "${listing.offer?.title || 'listing'}"`}
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button>
          <Button variant="danger" size="sm" onClick={save} isLoading={saving} disabled={reason.trim().length < 3}>Reject</Button>
        </>
      }
    >
      {error && <Notice kind="error">{error}</Notice>}
      <label className={labelClass} htmlFor="bx-reject-reason">Reason</label>
      <textarea
        id="bx-reject-reason"
        value={reason}
        maxLength={500}
        rows={3}
        onChange={(e) => setReason(e.target.value)}
        placeholder="Why this offer is not right for BenefitX"
        className={inputClass}
      />
      <p className="mt-1 text-xs text-gray-500">Kept in the audit log. It will be shown to the store or brand once they can submit offers themselves.</p>
    </Modal>
  );
}

function AgentHistoryModal({ listing, onClose }: { listing: Listing; onClose: () => void }) {
  const [checks, setChecks] = useState<AgentCheck[] | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    fetchAgentChecks(listing.id).then(setChecks).catch((err) => setError((err as Error).message));
  }, [listing.id]);

  return (
    <Modal title={`Agent checks: ${listing.offer?.title || 'listing'}`} onClose={onClose} wide>
      <p className="mb-3 text-xs text-gray-600">
        The agent re-checks each Ready and Live offer about once a day. It confirms the offer is active, unexpired and has codes,
        opens the brand's page and reads it. It does not try the code at checkout. Only a pass shows as agent-verified on the site.
      </p>
      {error ? (
        <Notice kind="error">{error}</Notice>
      ) : !checks ? (
        <p className="text-sm text-gray-500">Loading…</p>
      ) : checks.length === 0 ? (
        <p className="text-sm text-gray-500">No checks recorded yet.</p>
      ) : (
        <ul className="divide-y divide-gray-100">
          {checks.map((c) => (
            <li key={c.id} className="py-2.5">
              <div className="flex flex-wrap items-center gap-2">
                <span className="text-xs text-gray-500">{formatDateTime(c.ran_at)}</span>
                <Chip tone={AGENT_TONE[c.outcome]}>{AGENT_OUTCOME_LABEL[c.outcome]}</Chip>
                {c.action === 'stamped' && <Chip tone="green">Marked checked</Chip>}
                {c.action === 'paused' && <Chip tone="red">Paused the listing</Chip>}
              </div>
              {c.note && <p className="mt-1 text-sm text-gray-700">{c.note}</p>}
            </li>
          ))}
        </ul>
      )}
    </Modal>
  );
}

function FeedbackModal({ listing, report, onClose }: { listing: Listing; report: FeedbackReport; onClose: () => void }) {
  const f = report.by_listing[listing.id];
  const rows = report.latest.filter((r) => r.listing_id === listing.id);
  return (
    <Modal title={`What people said: ${listing.offer?.title || 'listing'}`} onClose={onClose} wide>
      <p className="mb-3 text-xs text-gray-600">
        Only people who claimed the offer can answer, once each (they can change it). Two or more "didn't work" answers in a week, outnumbering
        "worked", send the offer back to the checking agent. Answers never pause an offer on their own. The site shows the count once an offer has 3 answers.
      </p>
      {f && (
        <div className="mb-3 flex flex-wrap gap-1">
          <Chip tone="green">{f.worked} worked</Chip>
          <Chip tone={f.failed > f.worked ? 'red' : 'gray'}>{f.failed} didn't work</Chip>
          {f.saved_total > 0 && <Chip tone="blue">₹{f.saved_total.toLocaleString('en-IN')} saved, as entered by employees</Chip>}
          {f.saves > 0 && <Chip>Saved for later by {f.saves}</Chip>}
        </div>
      )}
      {rows.length === 0 ? <p className="text-sm text-gray-500">No answers yet.</p> : (
        <ul className="divide-y divide-gray-100">
          {rows.map((r) => (
            <li key={`${r.email}-${r.at}`} className="py-2.5">
              <div className="flex flex-wrap items-center gap-2">
                <span className="text-xs text-gray-500">{formatDateTime(r.at)}</span>
                <span className="text-xs text-gray-700">{r.email}</span>
                <Chip tone={r.worked ? 'green' : 'red'}>{r.worked ? 'Worked' : FEEDBACK_REASON_LABEL[r.reason ?? 'other']}</Chip>
                {r.saved_amount ? <Chip tone="blue">Saved ₹{r.saved_amount.toLocaleString('en-IN')}</Chip> : null}
              </div>
              {r.note && <p className="mt-1 text-sm text-gray-700">{r.note}</p>}
            </li>
          ))}
        </ul>
      )}
    </Modal>
  );
}

/** Featured (paid) slots for one listing. Featured offers are shown first and always labelled "Sponsored". */
function FeatureModal({ listing, placements, onClose, onChanged }: {
  listing: Listing; placements: Placement[]; onClose: () => void; onChanged: (msg: string) => Promise<void>;
}) {
  const today = todayIST();
  const plus = (d: string, n: number) => new Date(new Date(d + 'T00:00:00Z').getTime() + n * 864e5).toISOString().slice(0, 10);
  const [editId, setEditId] = useState<string | null>(null);
  const [starts, setStarts] = useState(today);
  const [ends, setEnds] = useState(plus(today, 13));
  const [amount, setAmount] = useState('');
  const [note, setNote] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const title = listing.offer?.title || 'Listing';

  const check = (): string | null => {
    if (!starts || !ends) return 'Pick both dates.';
    if (ends < starts) return 'The end date is before the start date.';
    if (plus(starts, 180) < ends) return 'Feature for up to 180 days at a time.';
    if (!editId && ends < today) return 'Those dates are in the past.';
    if (amount && !/^\d{1,9}$/.test(amount)) return 'Enter the amount in whole rupees, or leave it blank.';
    return null;
  };
  const edit = (p: Placement) => { setEditId(p.id); setStarts(p.starts_on); setEnds(p.ends_on); setAmount(p.amount_inr == null ? '' : String(p.amount_inr)); setNote(p.note || ''); setError(''); };
  const save = async () => {
    const bad = check();
    if (bad) { setError(bad); return; }
    setSaving(true); setError('');
    try {
      await savePlacement({ id: editId, listing_id: listing.id, starts_on: starts, ends_on: ends, amount_inr: amount ? Number(amount) : null, note });
      await onChanged(`${title} featured ${formatDate(starts)} to ${formatDate(ends)}.`);
      onClose();
    } catch (e) { setError((e as Error).message); setSaving(false); }
  };
  const remove = async (p: Placement) => {
    if (!window.confirm(`Stop featuring ${title} for ${formatDate(p.starts_on)} to ${formatDate(p.ends_on)}?`)) return;
    setSaving(true); setError('');
    try { await deletePlacement(p.id); await onChanged(`Featured slot removed from ${title}.`); onClose(); }
    catch (e) { setError((e as Error).message); setSaving(false); }
  };

  return (
    <Modal title={`Feature "${title}"`} onClose={onClose}
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" disabled={saving} onClick={save}>{saving ? 'Saving…' : editId ? 'Save changes' : 'Feature it'}</Button></>}>
      <p className="text-sm text-gray-600">Featured offers are shown first on the home page, their category and brand page, and in the feeds for AI assistants. They are always labelled "Sponsored". The brand sees the dates in its report, not the amount.</p>
      {error && <div className="mt-3"><Notice kind="error">{error}</Notice></div>}
      {placements.length > 0 && (
        <ul className="mt-4 divide-y divide-gray-100 rounded-lg border border-gray-200">
          {placements.map((p) => (
            <li key={p.id} className="flex items-center justify-between gap-2 px-3 py-2 text-sm">
              <span>
                {formatDate(p.starts_on)} – {formatDate(p.ends_on)}
                {p.starts_on <= today && p.ends_on >= today && <Chip tone="amber">Now</Chip>}
                {p.ends_on < today && <Chip>Ended</Chip>}
                {p.amount_inr != null && <span className="ml-2 text-xs text-gray-500">₹{p.amount_inr.toLocaleString('en-IN')}</span>}
              </span>
              <span className="flex gap-3 text-xs">
                <button type="button" className="font-medium text-blue-700 hover:underline" onClick={() => edit(p)}>Edit</button>
                <button type="button" className="font-medium text-red-700 hover:underline" onClick={() => remove(p)}>Remove</button>
              </span>
            </li>
          ))}
        </ul>
      )}
      <p className="mt-4 text-sm font-semibold text-gray-900">{editId ? 'Change dates' : 'New featured slot'}</p>
      <div className="mt-2 grid grid-cols-2 gap-3">
        <div><label className={labelClass} htmlFor="pl-start">From</label><input id="pl-start" type="date" className={inputClass} value={starts} onChange={(e) => setStarts(e.target.value)} /></div>
        <div><label className={labelClass} htmlFor="pl-end">Until (inclusive)</label><input id="pl-end" type="date" className={inputClass} value={ends} onChange={(e) => setEnds(e.target.value)} /></div>
        <div><label className={labelClass} htmlFor="pl-amt">Amount paid, ₹ <span className="font-normal text-gray-400">(optional)</span></label><input id="pl-amt" inputMode="numeric" className={inputClass} value={amount} onChange={(e) => setAmount(e.target.value.trim())} /></div>
        <div><label className={labelClass} htmlFor="pl-note">Note <span className="font-normal text-gray-400">(optional)</span></label><input id="pl-note" className={inputClass} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Invoice number" /></div>
      </div>
      {editId && <button type="button" className="mt-2 text-xs text-gray-600 hover:underline" onClick={() => { setEditId(null); setStarts(today); setEnds(plus(today, 13)); setAmount(''); setNote(''); }}>Add a new slot instead</button>}
    </Modal>
  );
}
