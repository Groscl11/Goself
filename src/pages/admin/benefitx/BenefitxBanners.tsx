import { useCallback, useEffect, useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { ArrowDown, ArrowUp, ImageIcon, Upload } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { fetchEmployers, formatDate, type Employer } from './benefitxApi';
import { SITE } from './cashbackApi';
import {
  AUDIENCE_LABEL, LINK_OK, PLACEMENTS, deleteBanner, discardUpload, fetchBanners, reorderBanners, saveBanner, setBannerActive,
  toLocalInput, uploadBannerImage, type Audience, type Banner, type BannerInput, type BannerState, type Placement,
} from './bannersApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const STATE: Record<BannerState, { label: string; tone: 'green' | 'blue' | 'gray' | 'amber' }> = {
  live: { label: 'Live', tone: 'green' }, scheduled: { label: 'Scheduled', tone: 'blue' },
  paused: { label: 'Paused', tone: 'gray' }, ended: { label: 'Ended', tone: 'amber' },
};
const num = (n: number) => n.toLocaleString('en-IN');
const ctrText = (b: Banner) => (b.ctr == null ? '—' : `${b.ctr.toFixed(2)}%`);
const when = (iso: string | null) => (iso ? `${formatDate(iso)}, ${new Date(iso).toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit' })}` : null);

const toInput = (b: Banner): BannerInput => ({
  id: b.id, placement: b.placement, title: b.title, subtitle: b.subtitle || '', image_url: b.image_url || '', alt_text: b.alt_text || '',
  link_url: b.link_url || '', cta_label: b.cta_label || '', starts_at: toLocalInput(b.starts_at), ends_at: toLocalInput(b.ends_at),
  is_active: b.is_active, audience: b.audience, employer_slug: b.employer_slug || '',
});
const blank = (placement: Placement): BannerInput => ({
  id: null, placement, title: '', subtitle: '', image_url: '', alt_text: '', link_url: '', cta_label: '', starts_at: '', ends_at: '',
  is_active: true, audience: 'all', employer_slug: '',
});

/** Marketing banners on the BenefitX site: create, schedule, order, pause and measure them per placement. */
export function BenefitxBanners() {
  const [params, setParams] = useSearchParams();
  const placement = (PLACEMENTS.find((p) => p.id === params.get('placement'))?.id || 'home_hero') as Placement;
  const [rows, setRows] = useState<Banner[] | null>(null);
  const [employers, setEmployers] = useState<Employer[]>([]);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [edit, setEdit] = useState<BannerInput | null>(null);
  const [preview, setPreview] = useState<Banner | null>(null);

  const load = useCallback(async () => {
    try { const [b, e] = await Promise.all([fetchBanners(), fetchEmployers()]); setRows(b); setEmployers(e.filter((x) => x.is_active)); }
    catch (err) { setError((err as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (work: () => Promise<string>) => {
    setError(''); setSuccess('');
    try { setSuccess(await work()); await load(); } catch (err) { setError((err as Error).message); }
  };

  const list = useMemo(() => (rows || []).filter((b) => b.placement === placement), [rows, placement]);
  const counts = useMemo(() => {
    const c: Partial<Record<Placement, number>> = {};
    for (const b of rows || []) if (b.state === 'live') c[b.placement] = (c[b.placement] || 0) + 1;
    return c;
  }, [rows]);
  const totals = useMemo(() => list.reduce((t, b) => ({ imp: t.imp + b.impressions, clk: t.clk + b.clicks, imp7: t.imp7 + b.impressions_7d, clk7: t.clk7 + b.clicks_7d }), { imp: 0, clk: 0, imp7: 0, clk7: 0 }), [list]);
  const meta = PLACEMENTS.find((p) => p.id === placement)!;

  const move = (b: Banner, dir: -1 | 1) => run(async () => {
    const ids = list.map((x) => x.id);
    const i = ids.indexOf(b.id), j = i + dir;
    if (j < 0 || j >= ids.length) return 'Already there.';
    [ids[i], ids[j]] = [ids[j], ids[i]];
    await reorderBanners(placement, ids);
    return `Moved "${b.title}" ${dir < 0 ? 'up' : 'down'}.`;
  });

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Banners"
        subtitle="Marketing banners on the BenefitX site. Write only what is true today: a banner never creates an offer, a rate or a brand partnership."
        actions={<Button size="sm" onClick={() => setEdit(blank(placement))}>Add banner</Button>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <div className="mb-4 flex flex-wrap gap-2" role="tablist" aria-label="Placements">
        {PLACEMENTS.map((p) => (
          <button key={p.id} type="button" role="tab" aria-selected={placement === p.id} onClick={() => setParams(p.id === 'home_hero' ? {} : { placement: p.id })}
            className={`rounded-full px-3 py-1.5 text-xs font-semibold ${placement === p.id ? 'bg-blue-600 text-white' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>
            {p.label}{counts[p.id] ? ` · ${counts[p.id]} live` : ''}
          </button>
        ))}
      </div>

      <div className="mb-4 grid grid-cols-2 gap-3 md:grid-cols-4">
        <Card><p className="text-xs text-gray-500">Impressions, all time</p><p className="mt-1 text-xl font-bold text-gray-900">{num(totals.imp)}</p><p className="mt-0.5 text-xs text-gray-500">{num(totals.imp7)} in 7 days</p></Card>
        <Card><p className="text-xs text-gray-500">Clicks, all time</p><p className="mt-1 text-xl font-bold text-gray-900">{num(totals.clk)}</p><p className="mt-0.5 text-xs text-gray-500">{num(totals.clk7)} in 7 days</p></Card>
        <Card><p className="text-xs text-gray-500">Click-through rate</p><p className="mt-1 text-xl font-bold text-gray-900">{totals.imp ? `${((100 * totals.clk) / totals.imp).toFixed(2)}%` : '—'}</p><p className="mt-0.5 text-xs text-gray-500">{totals.imp7 ? `${((100 * totals.clk7) / totals.imp7).toFixed(2)}% in 7 days` : 'No views in 7 days'}</p></Card>
        <Card><p className="text-xs text-gray-500">Where it shows</p><p className="mt-1 text-sm font-semibold text-gray-900">{meta.where}</p><p className="mt-0.5 text-xs text-gray-500">Image: {meta.size}</p></Card>
      </div>
      {!meta.onSite && <Notice kind="error">The site does not show the "{meta.label}" placement yet. Banners saved here are stored and counted once the page adds it.</Notice>}

      <Card padding="none">
        {!rows ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : list.length === 0 ? (
          <EmptyState title="No banners here yet" body="When a placement has no live banner the site shows nothing there, so there is never an empty box."
            action={<Button size="sm" onClick={() => setEdit(blank(placement))}>Add banner</Button>} />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Order</th><th className={thClass}>Banner</th><th className={thClass}>Schedule</th><th className={thClass}>Audience</th>
                <th className={thClass}>Performance</th><th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {list.map((b, i) => (
                  <tr key={b.id}>
                    <td className={tdClass}>
                      <div className="flex flex-col items-center gap-1">
                        <button type="button" aria-label={`Move ${b.title} up`} disabled={i === 0} onClick={() => move(b, -1)} className="rounded p-1 text-gray-500 hover:bg-gray-100 disabled:opacity-30"><ArrowUp className="h-4 w-4" /></button>
                        <span className="text-xs font-semibold text-gray-700">{i + 1}</span>
                        <button type="button" aria-label={`Move ${b.title} down`} disabled={i === list.length - 1} onClick={() => move(b, 1)} className="rounded p-1 text-gray-500 hover:bg-gray-100 disabled:opacity-30"><ArrowDown className="h-4 w-4" /></button>
                      </div>
                    </td>
                    <td className={tdClass}>
                      <div className="flex items-start gap-3">
                        <button type="button" onClick={() => setPreview(b)} aria-label={`Preview ${b.title}`} className="h-14 w-24 flex-shrink-0 overflow-hidden rounded-md bg-gradient-to-r from-blue-800 to-blue-500">
                          {b.image_url ? <img src={b.image_url} alt="" className="h-full w-full object-cover" loading="lazy" /> : <ImageIcon className="m-auto h-5 w-5 text-white/70" />}
                        </button>
                        <div className="min-w-0">
                          <p className="font-semibold text-gray-900">{b.title}</p>
                          {b.subtitle && <p className="max-w-sm truncate text-xs text-gray-500">{b.subtitle}</p>}
                          <div className="mt-1 flex flex-wrap gap-1">
                            <Chip tone={STATE[b.state].tone}>{STATE[b.state].label}</Chip>
                            {b.link_url ? <Chip title={b.link_url}>{b.cta_label || 'Linked'} → {b.link_url.startsWith('/') ? b.link_url : new URL(b.link_url).host}</Chip> : <Chip tone="gray">No link</Chip>}
                          </div>
                        </div>
                      </div>
                    </td>
                    <td className={tdClass}>
                      <p className="text-xs">{when(b.starts_at) ? `From ${when(b.starts_at)}` : 'From now'}</p>
                      <p className="text-xs text-gray-500">{when(b.ends_at) ? `Until ${when(b.ends_at)}` : 'No end date'}</p>
                    </td>
                    <td className={tdClass}>
                      <Chip tone={b.audience === 'all' ? 'gray' : 'teal'}>{AUDIENCE_LABEL[b.audience]}</Chip>
                      {b.employer_slug && <p className="mt-1 text-xs text-gray-500">{employers.find((e) => e.slug === b.employer_slug)?.name || b.employer_slug}</p>}
                    </td>
                    <td className={tdClass}>
                      <p className="text-xs"><b className="text-gray-900">{num(b.impressions)}</b> views · <b className="text-gray-900">{num(b.clicks)}</b> clicks</p>
                      <p className="text-xs text-gray-500">CTR {ctrText(b)} · 7 days: {num(b.impressions_7d)} / {num(b.clicks_7d)}</p>
                    </td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${b.title}`} items={[
                        { label: 'Edit', onSelect: () => setEdit(toInput(b)) },
                        { label: 'Preview', onSelect: () => setPreview(b) },
                        b.is_active
                          ? { label: 'Pause', onSelect: () => run(async () => { await setBannerActive(b.id, false); return `"${b.title}" paused. It leaves the site within a minute.`; }) }
                          : { label: 'Resume', onSelect: () => run(async () => { await setBannerActive(b.id, true); return `"${b.title}" resumed.`; }) },
                        { label: 'Delete…', danger: true, onSelect: () => {
                          if (window.confirm(`Delete "${b.title}"? Its image and its view and click counts are removed too. This cannot be undone.`))
                            run(async () => { await deleteBanner(b.id); return `"${b.title}" deleted.`; });
                        } },
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      <p className="mt-3 text-xs text-gray-500">The site shows up to 8 live banners per placement, in this order, and rotates them every 7 seconds. Views are counted once per visitor per 30 minutes when at least half the banner is on screen; clicks once per visitor per minute. Changes reach the site within a minute.</p>

      {edit && <Editor initial={edit} employers={employers} onClose={() => setEdit(null)} onSaved={(msg) => { setEdit(null); setSuccess(msg); load(); }} />}
      {preview && <PreviewModal b={preview} onClose={() => setPreview(null)} />}
    </BenefitxLayout>
  );
}

/** Roughly what visitors see: the same layout, colours and crop as the site's banner. */
function BannerPreview({ v, strip, top = false }: { v: Pick<BannerInput, 'title' | 'subtitle' | 'image_url' | 'alt_text' | 'cta_label'>; strip: boolean; top?: boolean }) {
  return (
    <div className={`relative overflow-hidden rounded-2xl bg-gradient-to-r from-[#1f33ad] via-[#2748d4] to-[#3f6fe6] text-white ${strip ? 'flex items-center gap-4 p-4' : `flex ${top ? 'aspect-[1152/300]' : 'aspect-[16/5]'} min-h-[180px] items-end p-6`}`}>
      {v.image_url && (strip
        ? <img src={v.image_url} alt={v.alt_text} className="h-16 w-28 flex-shrink-0 rounded-lg object-cover" />
        : <><img src={v.image_url} alt={v.alt_text} className="absolute inset-0 h-full w-full object-cover" /><span className="absolute inset-0 bg-gradient-to-r from-[#0a1030]/80 via-[#0a1030]/45 to-transparent" /></>)}
      <div className="relative grid max-w-md gap-1.5">
        <p className={`${strip ? 'text-base' : 'text-2xl'} font-bold leading-tight tracking-tight`}>{v.title || 'Banner title'}</p>
        {v.subtitle && <p className="text-sm text-blue-100">{v.subtitle}</p>}
        {v.cta_label && <span className="mt-1 inline-flex w-max items-center rounded-full bg-amber-400 px-3 py-1 text-xs font-bold text-amber-950">{v.cta_label} →</span>}
      </div>
    </div>
  );
}

function PreviewModal({ b, onClose }: { b: Banner; onClose: () => void }) {
  return (
    <Modal title={`Preview: ${b.title}`} onClose={onClose} wide>
      <BannerPreview v={{ title: b.title, subtitle: b.subtitle || '', image_url: b.image_url || '', alt_text: b.alt_text || '', cta_label: b.cta_label || '' }} strip={b.placement === 'home_strip'} top={b.placement.endsWith('_top')} />
      <div className="mt-3 text-xs text-gray-500">
        <p>{PLACEMENTS.find((p) => p.id === b.placement)?.where}</p>
        {b.link_url && <p className="mt-1">Opens <a className="font-medium text-blue-700 underline" href={b.link_url.startsWith('/') ? SITE + b.link_url : b.link_url} target="_blank" rel="noopener noreferrer">{b.link_url}</a>{b.link_url.startsWith('/') ? '' : ' in a new tab (marked sponsored)'}.</p>}
        {(() => { const path = PLACEMENTS.find((p) => p.id === b.placement)?.path || '/'; return <p className="mt-1">On the site: <a className="font-medium text-blue-700 underline" href={SITE + path} target="_blank" rel="noopener noreferrer">{SITE.replace('https://', '') + (path === '/' ? '' : path)}</a>. Paused, scheduled and members-only banners do not show to signed-out visitors.</p>; })()}
      </div>
    </Modal>
  );
}

function Editor({ initial, employers, onClose, onSaved }: { initial: BannerInput; employers: Employer[]; onClose: () => void; onSaved: (msg: string) => void }) {
  const [v, setV] = useState<BannerInput>(initial);
  const [busy, setBusy] = useState(false);
  const [uploading, setUploading] = useState(false);
  const [uploaded, setUploaded] = useState<string[]>([]);
  const [err, setErr] = useState('');
  const set = (k: keyof BannerInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value });

  const upload = async (file: File | undefined) => {
    if (!file) return;
    setErr(''); setUploading(true);
    try { const url = await uploadBannerImage(v.placement, file); setUploaded((u) => [...u, url]); setV((x) => ({ ...x, image_url: url })); }
    catch (e) { setErr((e as Error).message); }
    setUploading(false);
  };
  // Files uploaded in this editor but not kept are removed, so the bucket only holds images in use.
  const cleanup = (keep: string | null) => Promise.all(uploaded.filter((u) => u !== keep).map((u) => discardUpload(u).catch(() => undefined)));
  const close = () => { cleanup(initial.image_url || null); onClose(); };

  const problems = [
    v.title.trim().length < 2 && 'Add a title.',
    v.image_url && v.alt_text.trim().length < 3 && 'Describe the image for screen readers (alt text).',
    v.link_url && !LINK_OK.test(v.link_url.trim()) && 'The link must be a page on the site ("/brands/myntra") or an https:// address.',
    v.cta_label && !v.link_url && 'A button needs a link.',
    v.starts_at && v.ends_at && v.ends_at <= v.starts_at && 'The end must be after the start.',
    v.audience === 'employer' && !v.employer_slug && 'Choose the employer.',
  ].filter(Boolean) as string[];

  const save = async () => {
    setBusy(true); setErr('');
    try {
      await saveBanner(v);
      await cleanup(v.image_url || null);
      if (initial.image_url && initial.image_url !== v.image_url) await discardUpload(initial.image_url).catch(() => undefined);
      onSaved(v.id ? `"${v.title}" saved.` : `"${v.title}" added.`);
    } catch (e) { setErr((e as Error).message); setBusy(false); }
  };
  const meta = PLACEMENTS.find((p) => p.id === v.placement)!;

  return (
    <Modal title={v.id ? `Edit ${initial.title}` : 'Add banner'} onClose={close} wide
      footer={<><Button variant="secondary" size="sm" onClick={close}>Cancel</Button><Button size="sm" onClick={save} disabled={busy || uploading || problems.length > 0}>{busy ? 'Saving…' : 'Save'}</Button></>}>
      {err && <Notice kind="error" onClose={() => setErr('')}>{err}</Notice>}
      <p className={labelClass}>Preview</p>
      <BannerPreview v={v} strip={v.placement === 'home_strip'} top={v.placement.endsWith('_top')} />
      <div className="mt-4 grid gap-3 md:grid-cols-2">
        <div>
          <label className={labelClass} htmlFor="bn-place">Placement</label>
          <select id="bn-place" className={inputClass} value={v.placement} onChange={(e) => setV({ ...v, placement: e.target.value as Placement })}>
            {PLACEMENTS.map((p) => <option key={p.id} value={p.id}>{p.label}{p.onSite ? '' : ' (not on the site yet)'}</option>)}
          </select>
          <p className="mt-1 text-xs text-gray-500">{meta.where}</p>
        </div>
        <div>
          <p className={labelClass}>Image <span className="font-normal text-gray-400">(optional; {meta.size}, PNG, JPG or WebP, up to 2 MB)</span></p>
          <div className="flex items-center gap-2">
            <label className="flex flex-1 cursor-pointer items-center justify-center gap-1.5 rounded-lg border border-dashed border-gray-300 px-3 py-2 text-sm font-medium text-gray-700 hover:bg-gray-50">
              <Upload className="h-4 w-4" />{uploading ? 'Uploading…' : v.image_url ? 'Replace image' : 'Upload image'}
              <input type="file" accept="image/png,image/jpeg,image/webp" className="sr-only" disabled={uploading} onChange={(e) => { upload(e.target.files?.[0]); e.target.value = ''; }} />
            </label>
            {v.image_url && <Button variant="ghost" size="sm" onClick={() => setV({ ...v, image_url: '', alt_text: '' })}>Remove</Button>}
          </div>
        </div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bn-title">Title</label><input id="bn-title" className={inputClass} maxLength={90} value={v.title} onChange={set('title')} placeholder="e.g. Gift card prices compared every day" /></div>
        <div className="md:col-span-2"><label className={labelClass} htmlFor="bn-sub">Subtitle <span className="font-normal text-gray-400">(optional)</span></label><input id="bn-sub" className={inputClass} maxLength={180} value={v.subtitle} onChange={set('subtitle')} /></div>
        {v.image_url && <div className="md:col-span-2"><label className={labelClass} htmlFor="bn-alt">Image description (alt text)</label><input id="bn-alt" className={inputClass} maxLength={160} value={v.alt_text} onChange={set('alt_text')} placeholder="What the image shows, for screen readers and search" /></div>}
        <div><label className={labelClass} htmlFor="bn-link">Link <span className="font-normal text-gray-400">(optional)</span></label><input id="bn-link" className={`${inputClass} font-mono`} maxLength={300} value={v.link_url} onChange={set('link_url')} placeholder="/brands/demo-books or https://…" /></div>
        <div><label className={labelClass} htmlFor="bn-cta">Button label <span className="font-normal text-gray-400">(optional)</span></label><input id="bn-cta" className={inputClass} maxLength={30} value={v.cta_label} onChange={set('cta_label')} placeholder="e.g. See brands" /></div>
        <div><label className={labelClass} htmlFor="bn-from">Starts <span className="font-normal text-gray-400">(blank = now)</span></label><input id="bn-from" type="datetime-local" className={inputClass} value={v.starts_at} onChange={set('starts_at')} /></div>
        <div><label className={labelClass} htmlFor="bn-until">Ends <span className="font-normal text-gray-400">(blank = no end)</span></label><input id="bn-until" type="datetime-local" className={inputClass} value={v.ends_at} onChange={set('ends_at')} /></div>
        <div>
          <label className={labelClass} htmlFor="bn-aud">Who sees it</label>
          <select id="bn-aud" className={inputClass} value={v.audience} onChange={(e) => setV({ ...v, audience: e.target.value as Audience })}>
            {(Object.keys(AUDIENCE_LABEL) as Audience[]).map((a) => <option key={a} value={a}>{AUDIENCE_LABEL[a]}</option>)}
          </select>
        </div>
        {v.audience === 'employer' && (
          <div>
            <label className={labelClass} htmlFor="bn-emp">Employer</label>
            <select id="bn-emp" className={inputClass} value={v.employer_slug} onChange={set('employer_slug')}>
              <option value="">Choose…</option>
              {employers.map((e) => <option key={e.slug} value={e.slug}>{e.name}</option>)}
            </select>
          </div>
        )}
        <label className="flex items-center gap-2 text-sm text-gray-700 md:col-span-2"><input type="checkbox" checked={v.is_active} onChange={(e) => setV({ ...v, is_active: e.target.checked })} />Live on the site (within its dates)</label>
      </div>
      {problems.length > 0 && <ul className="mt-3 list-disc pl-5 text-xs text-amber-800">{problems.map((p) => <li key={p}>{p}</li>)}</ul>}
      <p className="mt-3 text-xs text-gray-500">Links to other sites open in a new tab and are marked as sponsored for search engines. Name a brand, rate or offer only if it is live on BenefitX now.</p>
    </Modal>
  );
}
