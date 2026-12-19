import { useCallback, useEffect, useMemo, useState } from 'react';
import { Plus } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { DashboardLayout } from '../../../components/layouts/DashboardLayout';
import { adminMenuItems } from '../adminMenuItems';
import {
  deleteEmployer, fetchEmployers, fetchListings, fetchMembers, saveEmployer, setEmployerActive, slugify,
  type Employer, type Listing, type MemberRow,
} from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

export function BenefitxEmployers() {
  const [employers, setEmployers] = useState<Employer[]>([]);
  const [listings, setListings] = useState<Listing[]>([]);
  const [members, setMembers] = useState<MemberRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [editing, setEditing] = useState<Employer | 'new' | null>(null);

  const load = useCallback(async () => {
    try {
      const [e, l, m] = await Promise.all([fetchEmployers(), fetchListings(), fetchMembers()]);
      setEmployers(e);
      setListings(l);
      setMembers(m);
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const stats = useMemo(() => {
    const map = new Map<string, { live: number; targeted: number; verified: number }>();
    const get = (id: string) => {
      if (!map.has(id)) map.set(id, { live: 0, targeted: 0, verified: 0 });
      return map.get(id)!;
    };
    listings.forEach((l) => l.employer_ids.forEach((id) => {
      const s = get(id);
      s.targeted += 1;
      if (l.status === 'live') s.live += 1;
    }));
    members.forEach((m) => { if (m.employer_id && m.verified_at) get(m.employer_id).verified += 1; });
    return map;
  }, [listings, members]);

  const openToAll = useMemo(() => listings.filter((l) => l.status === 'live' && l.audience === 'all_verified').length, [listings]);

  const run = async (done: string, work: () => Promise<void>) => {
    setError('');
    setSuccess('');
    try {
      await work();
      await load();
      setSuccess(done);
    } catch (err) {
      setError((err as Error).message);
    }
  };

  return (
    <DashboardLayout menuItems={adminMenuItems} title="BenefitX">
      <BenefitxHeader
        title="Employers"
        subtitle="Companies whose staff can unlock offers. A work email on one of these domains proves where someone works."
        actions={<Button size="sm" onClick={() => setEditing('new')}><Plus className="w-4 h-4 mr-1.5" />Add employer</Button>}
      />

      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <Card padding="none">
        {loading ? (
          <p className="px-6 py-10 text-center text-sm text-gray-500">Loading employers…</p>
        ) : employers.length === 0 ? (
          <EmptyState
            title="No employers yet"
            body="Add a company and its email domains, for example Accenture with accenture.com. Personal providers such as gmail.com are refused."
            action={<Button size="sm" onClick={() => setEditing('new')}><Plus className="w-4 h-4 mr-1.5" />Add employer</Button>}
          />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50">
                <tr>
                  <th className={thClass}>Employer</th>
                  <th className={thClass}>Work email domains</th>
                  <th className={thClass}>Offers</th>
                  <th className={thClass}>Verified employees</th>
                  <th className={thClass}>Status</th>
                  <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {employers.map((e) => {
                  const s = stats.get(e.id) || { live: 0, targeted: 0, verified: 0 };
                  return (
                    <tr key={e.id}>
                      <td className={tdClass}>
                        <div className="flex items-center gap-2.5">
                          <span
                            className="flex h-8 w-8 flex-shrink-0 items-center justify-center rounded-lg text-xs font-bold text-white"
                            style={{ backgroundColor: e.color || '#2748d4' }}
                            aria-hidden="true"
                          >
                            {e.name.slice(0, 2).toUpperCase()}
                          </span>
                          <div>
                            <p className="font-semibold text-gray-900">{e.name}</p>
                            <p className="text-xs text-gray-500">/corporate/{e.slug}</p>
                          </div>
                        </div>
                      </td>
                      <td className={tdClass}>
                        <div className="flex max-w-xs flex-wrap gap-1">
                          {e.domains.length === 0
                            ? <Chip tone="amber">No domain — nobody can verify</Chip>
                            : e.domains.map((d) => <Chip key={d}>@{d}</Chip>)}
                        </div>
                      </td>
                      <td className={tdClass}>
                        <span className="text-gray-900">{s.live + openToAll} live</span>
                        <p className="text-xs text-gray-500">{s.live} only for them · {openToAll} open to all</p>
                      </td>
                      <td className={tdClass}>{s.verified}</td>
                      <td className={tdClass}>
                        <Chip tone={e.is_active ? 'green' : 'gray'}>{e.is_active ? 'Shown' : 'Hidden'}</Chip>
                      </td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab
                          label={`Actions for ${e.name}`}
                          items={[
                            { label: 'Edit…', onSelect: () => setEditing(e) },
                            {
                              label: e.is_active ? 'Hide from BenefitX' : 'Show on BenefitX',
                              onSelect: () => run(`${e.name} is now ${e.is_active ? 'hidden' : 'shown'}.`, () => setEmployerActive(e.id, !e.is_active)),
                            },
                            {
                              label: 'Delete',
                              danger: true,
                              disabled: s.targeted > 0,
                              hint: s.targeted > 0 ? 'Listings still target this employer' : undefined,
                              onSelect: () => {
                                if (window.confirm(`Delete ${e.name}? This cannot be undone.`)) {
                                  run(`${e.name} deleted.`, () => deleteEmployer(e.id));
                                }
                              },
                            },
                          ]}
                        />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {editing && (
        <EmployerModal
          employer={editing === 'new' ? null : editing}
          onClose={() => setEditing(null)}
          onSaved={async (name) => {
            setEditing(null);
            await load();
            setSuccess(`${name} saved.`);
          }}
        />
      )}
    </DashboardLayout>
  );
}

function EmployerModal({ employer, onClose, onSaved }: { employer: Employer | null; onClose: () => void; onSaved: (name: string) => void }) {
  const [name, setName] = useState(employer?.name || '');
  const [slug, setSlug] = useState(employer?.slug || '');
  const [slugTouched, setSlugTouched] = useState(!!employer);
  const [domains, setDomains] = useState((employer?.domains || []).join(', '));
  const [color, setColor] = useState(employer?.color || '#2748d4');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  const cleanDomains = domains.split(/[\s,;]+/).map((d) => d.trim().toLowerCase().replace(/^@/, '')).filter(Boolean);
  const finalSlug = slugTouched ? slug : slugify(name);
  const valid = name.trim().length >= 2 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(finalSlug);

  const save = async () => {
    setSaving(true);
    setError('');
    try {
      await saveEmployer(employer?.id || null, { name: name.trim(), slug: finalSlug, domains: cleanDomains, color });
      onSaved(name.trim());
    } catch (e) {
      const msg = (e as Error).message;
      setError(msg.includes('benefitx_employers_slug_key') ? 'Another employer already uses that page address.' : msg);
      setSaving(false);
    }
  };

  return (
    <Modal
      title={employer ? `Edit ${employer.name}` : 'Add employer'}
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" size="sm" onClick={onClose}>Cancel</Button>
          <Button size="sm" onClick={save} isLoading={saving} disabled={!valid}>Save</Button>
        </>
      }
    >
      {error && <Notice kind="error">{error}</Notice>}
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="bx-emp-name">Company name</label>
          <input id="bx-emp-name" value={name} maxLength={80} onChange={(e) => setName(e.target.value)} placeholder="Accenture" className={inputClass} autoFocus />
        </div>
        <div>
          <label className={labelClass} htmlFor="bx-emp-domains">Work email domains</label>
          <input id="bx-emp-domains" value={domains} onChange={(e) => setDomains(e.target.value)} placeholder="accenture.com, accenture.in" className={inputClass} />
          <p className="mt-1 text-xs text-gray-500">Separate with commas. Each domain can belong to one employer only.</p>
        </div>
        <div className="grid grid-cols-3 gap-3">
          <div className="col-span-2">
            <label className={labelClass} htmlFor="bx-emp-slug">Page address</label>
            <div className="flex items-center">
              <span className="rounded-l-lg border border-r-0 border-gray-300 bg-gray-50 px-2 py-2 text-xs text-gray-500">/corporate/</span>
              <input
                id="bx-emp-slug"
                value={finalSlug}
                onChange={(e) => { setSlugTouched(true); setSlug(e.target.value.toLowerCase()); }}
                className={`${inputClass} rounded-l-none`}
              />
            </div>
            {employer && <p className="mt-1 text-xs text-amber-700">Changing this breaks links to the old address.</p>}
          </div>
          <div>
            <label className={labelClass} htmlFor="bx-emp-color">Colour</label>
            <input id="bx-emp-color" type="color" value={color} onChange={(e) => setColor(e.target.value)} className="h-[38px] w-full cursor-pointer rounded-lg border border-gray-300 p-1" />
          </div>
        </div>
      </div>
    </Modal>
  );
}
