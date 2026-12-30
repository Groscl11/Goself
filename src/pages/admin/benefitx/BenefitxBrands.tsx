import { useCallback, useEffect, useMemo, useState } from 'react';
import { Search, Upload } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { fetchBrandProfiles, formatDate, saveBrandProfile, uploadBrandLogo, type BrandProfileInput, type BrandRow } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const SITE = 'https://benefitx.netlify.app';
/** Logos shipped with the site are stored as /brand-logos/…; show them from the site. */
const abs = (u: string) => (u.startsWith('/') ? SITE + u : u);
const WEB_OK = /^https:\/\/[a-z0-9.-]+\.[a-z]{2,}(\/[^\s"'<>]*)?$/;

/** What the site shows for a brand: its own profile first, then the RewardHub brand record. */
const shown = (b: BrandRow) => {
  const p = b.profile && b.profile.is_active ? b.profile : null;
  return {
    logo: p?.logo_url || (b.profile?.is_active === false ? null : b.fallback?.logo_url) || null,
    website: p?.website_url || (b.profile?.is_active === false ? null : b.fallback?.website_url) || null,
    about: p?.about || (b.profile?.is_active === false ? null : b.fallback?.about) || null,
    tagline: p?.tagline || null,
  };
};

function Logo({ src, name }: { src: string | null; name: string }) {
  const initials = name.split(/[^A-Za-z0-9]+/).filter(Boolean).slice(0, 2).map((w) => w[0]).join('').toUpperCase() || '?';
  return src
    ? <img src={abs(src)} alt="" className="h-10 w-10 flex-none rounded-lg border border-gray-200 bg-white object-contain p-1" referrerPolicy="no-referrer" />
    : <span className="grid h-10 w-10 flex-none place-items-center rounded-lg bg-gray-100 text-xs font-bold text-gray-500">{initials}</span>;
}

export function BenefitxBrands() {
  const [rows, setRows] = useState<BrandRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<'all' | 'missing' | 'done'>('all');
  const [edit, setEdit] = useState<BrandRow | null>(null);

  const load = useCallback(async () => {
    try { setRows(await fetchBrandProfiles()); } catch (err) { setError((err as Error).message); } finally { setLoading(false); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const onSite = rows.filter((r) => r.on_site);
  const withLogo = onSite.filter((r) => shown(r).logo).length;
  const withAbout = onSite.filter((r) => shown(r).about).length;
  const list = useMemo(() => rows.filter((r) => {
    if (q && !r.name.toLowerCase().includes(q.toLowerCase())) return false;
    const s = shown(r), complete = !!(s.logo && s.about);
    return filter === 'all' || (filter === 'done' ? complete : !complete);
  }), [rows, q, filter]);

  const run = async (done: string, work: () => Promise<void>) => {
    setError(''); setSuccess('');
    try { await work(); await load(); setSuccess(done); } catch (err) { setError((err as Error).message); }
  };

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Brands"
        subtitle="Logo, one-line tagline, short description and website for each brand page on the site. Brands appear here once they have a live offer, gift card, store card or bank offer."
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-4 grid grid-cols-2 gap-3 md:grid-cols-4">
        {[
          ['Brands on the site', String(onSite.length), 'With at least one live item'],
          ['With a logo', `${withLogo} of ${onSite.length}`, 'Others show initials'],
          ['With a description', `${withAbout} of ${onSite.length}`, 'Shown as "About" and used by AI answers'],
          ['Set here', String(rows.filter((r) => r.profile).length), 'The rest use the RewardHub brand record'],
        ].map(([k, v, h]) => (
          <Card key={k}><p className="text-xs text-gray-500">{k}</p><p className="mt-1 text-xl font-bold text-gray-900">{v}</p><p className="mt-0.5 text-xs text-gray-500">{h}</p></Card>
        ))}
      </div>

      <div className="mb-3 flex flex-wrap items-center gap-2">
        <div className="relative w-full max-w-xs">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
          <input className={`${inputClass} pl-9`} placeholder="Search brands" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Search brands" />
        </div>
        {(['all', 'missing', 'done'] as const).map((f) => (
          <button key={f} type="button" onClick={() => setFilter(f)} aria-pressed={filter === f}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold ${filter === f ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            {f === 'all' ? 'All' : f === 'missing' ? 'Missing logo or description' : 'Complete'}
          </button>
        ))}
      </div>

      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : list.length === 0 ? (
          <EmptyState title={rows.length ? 'No brands match' : 'No brands yet'} body={rows.length ? 'Try another search or filter.' : 'A brand shows up here once it has a live offer, gift card or bank offer.'} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Brand</th><th className={thClass}>On the site</th><th className={thClass}>Profile</th><th className={thClass}>Updated</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {list.map((r) => {
                  const s = shown(r);
                  return (
                    <tr key={r.slug}>
                      <td className={tdClass}>
                        <div className="flex items-center gap-3">
                          <Logo src={s.logo} name={r.name} />
                          <div className="min-w-0">
                            <p className="font-semibold text-gray-900">{r.name}</p>
                            <p className="max-w-sm truncate text-xs text-gray-500">{s.tagline || `/brands/${r.slug}`}</p>
                          </div>
                        </div>
                      </td>
                      <td className={tdClass}>
                        <div className="flex max-w-xs flex-wrap gap-1">
                          {!r.on_site && <Chip tone="amber" title="Nothing live for this brand right now">Not on the site</Chip>}
                          {r.offers > 0 && <Chip tone="blue">{r.offers} offer{r.offers === 1 ? '' : 's'}</Chip>}
                          {r.gift_cards > 0 && <Chip>Gift card prices</Chip>}
                          {r.store > 0 && <Chip tone="teal">Gift store</Chip>}
                          {r.bank > 0 && <Chip>{r.bank} bank offer{r.bank === 1 ? '' : 's'}</Chip>}
                        </div>
                      </td>
                      <td className={tdClass}>
                        <div className="flex max-w-xs flex-wrap gap-1">
                          {r.profile?.is_active === false && <Chip tone="gray">Hidden</Chip>}
                          <Chip tone={s.logo ? 'green' : 'amber'}>{s.logo ? 'Logo' : 'No logo'}</Chip>
                          <Chip tone={s.about ? 'green' : 'amber'}>{s.about ? 'Description' : 'No description'}</Chip>
                          {s.website && <Chip tone="green">Website</Chip>}
                          {!r.profile && (s.logo || s.about || s.website) && <Chip tone="gray" title="Taken from the RewardHub brand record">From RewardHub</Chip>}
                        </div>
                      </td>
                      <td className={tdClass}>{r.profile ? formatDate(r.profile.updated_at.slice(0, 10)) : '—'}</td>
                      <td className={`${tdClass} text-right`}>
                        <Kebab label={`Actions for ${r.name}`} items={[
                          { label: 'Edit profile…', onSelect: () => setEdit(r) },
                          ...(r.on_site ? [{ label: 'Open brand page', onSelect: () => window.open(`${SITE}/brands/${r.slug}`, '_blank', 'noopener') }] : []),
                          ...(r.profile ? [{
                            label: r.profile.is_active ? 'Hide profile on the site' : 'Show profile on the site',
                            onSelect: () => run(`${r.name} profile is now ${r.profile!.is_active ? 'hidden' : 'shown'}.`, () => saveBrandProfile({
                              slug: r.slug, name: r.name, logo_url: r.profile!.logo_url || '', website_url: r.profile!.website_url || '',
                              tagline: r.profile!.tagline || '', about: r.profile!.about || '', is_active: !r.profile!.is_active,
                            })),
                          }] : []),
                        ]} />
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      <p className="mt-3 text-xs text-gray-500">The site picks up changes within an hour, or on the next deploy.</p>

      {edit && <EditBrand row={edit} onClose={() => setEdit(null)} onSaved={(name) => { setEdit(null); run(`${name} profile saved.`, async () => {}); }} />}
    </BenefitxLayout>
  );
}

function EditBrand({ row, onClose, onSaved }: { row: BrandRow; onClose: () => void; onSaved: (name: string) => void }) {
  const p = row.profile, f = row.fallback;
  const [v, setV] = useState<BrandProfileInput>({
    slug: row.slug, name: row.name,
    logo_url: p?.logo_url ?? f?.logo_url ?? '', website_url: p?.website_url ?? f?.website_url ?? '',
    tagline: p?.tagline ?? '', about: p?.about ?? f?.about ?? '', is_active: p?.is_active ?? true,
  });
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const set = (k: keyof BrandProfileInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value });

  const upload = async (file: File | undefined) => {
    if (!file) return;
    setErr(''); setBusy(true);
    try { setV((x) => ({ ...x, logo_url: '' })); const url = await uploadBrandLogo(row.slug, file); setV((x) => ({ ...x, logo_url: url })); }
    catch (e) { setErr((e as Error).message); } finally { setBusy(false); }
  };
  const save = async () => {
    setErr('');
    if (v.website_url && !WEB_OK.test(v.website_url.trim())) { setErr('Website must start with https:// and be a plain address.'); return; }
    setBusy(true);
    try { await saveBrandProfile(v); onSaved(v.name); } catch (e) { setErr((e as Error).message); setBusy(false); }
  };

  return (
    <Modal title={`${row.name}: brand profile`} onClose={onClose} wide
      footer={<><Button variant="secondary" size="sm" onClick={onClose}>Cancel</Button><Button size="sm" onClick={save} disabled={busy}>{busy ? 'Saving…' : 'Save'}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      <div className="grid gap-4 md:grid-cols-[1fr_200px]">
        <div className="space-y-4">
          <div>
            <label className={labelClass} htmlFor="bp-tagline">Tagline <span className="font-normal text-gray-400">(one line, up to 120 characters)</span></label>
            <input id="bp-tagline" className={inputClass} maxLength={120} value={v.tagline} onChange={set('tagline')} placeholder="e.g. Fashion and lifestyle shopping" />
          </div>
          <div>
            <label className={labelClass} htmlFor="bp-about">About <span className="font-normal text-gray-400">(plain facts, up to 800 characters; a blank line starts a new paragraph)</span></label>
            <textarea id="bp-about" className={`${inputClass} min-h-[140px]`} maxLength={800} value={v.about} onChange={set('about')} placeholder="What the brand sells and where. Shown on its page and given to AI assistants." />
            <p className="mt-1 text-right text-xs text-gray-400">{v.about.length}/800</p>
          </div>
          <div>
            <label className={labelClass} htmlFor="bp-web">Official website</label>
            <input id="bp-web" className={inputClass} value={v.website_url} onChange={set('website_url')} placeholder="https://www.example.com" inputMode="url" />
          </div>
          <label className="flex items-center gap-2 text-sm text-gray-700">
            <input type="checkbox" checked={v.is_active} onChange={(e) => setV({ ...v, is_active: e.target.checked })} />
            Show this profile on the site
          </label>
        </div>
        <div>
          <p className={labelClass}>Logo</p>
          <div className="grid h-40 place-items-center rounded-xl border border-dashed border-gray-300 bg-white p-4">
            {v.logo_url ? <img src={abs(v.logo_url)} alt={`${row.name} logo`} className="max-h-full max-w-full object-contain" referrerPolicy="no-referrer" /> : <span className="text-xs text-gray-400">No logo</span>}
          </div>
          <label className="mt-2 flex cursor-pointer items-center justify-center gap-1.5 rounded-lg border border-gray-300 px-3 py-2 text-sm font-medium text-gray-700 hover:bg-gray-50">
            <Upload className="h-4 w-4" />{busy ? 'Uploading…' : 'Upload'}
            <input type="file" accept="image/png,image/jpeg,image/webp" className="sr-only" onChange={(e) => upload(e.target.files?.[0])} disabled={busy} />
          </label>
          {v.logo_url && <button type="button" className="mt-1 w-full text-xs text-gray-500 hover:text-red-600" onClick={() => setV({ ...v, logo_url: '' })}>Remove logo</button>}
          <p className="mt-2 text-xs text-gray-500">Square PNG, JPG or WebP, up to 512 KB. Use only the brand's official logo, with its permission where needed.</p>
        </div>
      </div>
    </Modal>
  );
}
