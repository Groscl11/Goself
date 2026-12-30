import { useCallback, useEffect, useState } from 'react';
import { AlertTriangle, Plus } from 'lucide-react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout, SECTIONS, SECTION_GROUPS, type Scope } from './managerAccess';
import { fetchManagers, removeManager, saveManager, type Manager } from './managersApi';
import { formatDate } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const MANAGE_LINK = `${window.location.origin}/admin/benefitx/manage`;
const LABEL = Object.fromEntries(SECTIONS.map((s) => [s.scope, s.label])) as Record<Scope, string>;
const CAUTION = new Set(SECTIONS.filter((s) => s.caution).map((s) => s.scope));
const STARTER: Scope[] = ['offers', 'brands', 'banners'];

export function BenefitxManagers() {
  const [rows, setRows] = useState<Manager[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [edit, setEdit] = useState<{ email: string; sections: Scope[]; existing: boolean } | null>(null);
  const [saving, setSaving] = useState(false);
  const [confirm, setConfirm] = useState<Manager | null>(null);

  const load = useCallback(async () => {
    try { setRows(await fetchManagers()); } catch (err) { setError((err as Error).message); } finally { setLoading(false); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const submit = async () => {
    if (!edit) return;
    setSaving(true); setError(''); setSuccess('');
    try {
      await saveManager(edit.email, edit.sections);
      setSuccess(edit.existing ? `Updated ${edit.email}.` : `${edit.email} is now a BenefitX manager. Send them the manager link.`);
      setEdit(null); await load();
    } catch (err) { setError((err as Error).message); } finally { setSaving(false); }
  };

  const remove = async (m: Manager) => {
    setConfirm(null); setError(''); setSuccess('');
    try { await removeManager(m.user_id); setSuccess(`${m.email} can no longer manage BenefitX.`); await load(); }
    catch (err) { setError((err as Error).message); }
  };

  const toggle = (scope: Scope, on: boolean) => edit && setEdit({
    ...edit, sections: on ? [...edit.sections, scope] : edit.sections.filter((s) => s !== scope),
  });
  const toggleGroup = (group: string, on: boolean) => {
    if (!edit) return;
    const scopes = SECTIONS.filter((s) => s.group === group).map((s) => s.scope);
    setEdit({ ...edit, sections: on ? [...new Set([...edit.sections, ...scopes])] : edit.sections.filter((s) => !scopes.includes(s)) });
  };

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Managers"
        subtitle="People who can run parts of BenefitX without being Goself admins. They see only the sections you tick."
        actions={<Button onClick={() => setEdit({ email: '', sections: STARTER, existing: false })}><Plus className="mr-1 h-4 w-4" />Add manager</Button>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}

      <Card className="mb-4">
        <p className="text-sm font-semibold text-gray-900">How to add someone</p>
        <ol className="mt-2 list-decimal space-y-1 pl-5 text-sm text-gray-700">
          <li>They create their own Goself account at <span className="font-mono">{window.location.origin}/signup</span> with their work email.</li>
          <li>You add that email here and tick the sections they may run.</li>
          <li>They sign in, then open <span className="font-mono">{MANAGE_LINK}</span>. Ask them to bookmark it.</li>
        </ol>
        <button type="button" className="mt-3 text-xs font-semibold text-blue-700 hover:underline"
          onClick={() => navigator.clipboard?.writeText(MANAGE_LINK).then(() => setSuccess('Manager link copied.'))}>Copy the manager link</button>
      </Card>

      <Card padding="none">
        {loading ? <p className="px-6 py-10 text-center text-sm text-gray-500">Loading…</p> : rows.length === 0 ? (
          <EmptyState title="No managers yet" body="Add someone who already has a Goself account to let them run parts of BenefitX." />
        ) : (
          <div className="overflow-x-auto">
            <table className="min-w-full divide-y divide-gray-200">
              <thead className="bg-gray-50"><tr>
                <th className={thClass}>Person</th><th className={thClass}>Can manage</th><th className={thClass}>Last signed in</th><th className={thClass}>Added</th>
                <th className={`${thClass} text-right`}><span className="sr-only">Actions</span></th>
              </tr></thead>
              <tbody className="divide-y divide-gray-100">
                {rows.map((m) => (
                  <tr key={m.user_id}>
                    <td className={tdClass}><p className="font-semibold text-gray-900">{m.full_name || m.email}</p>{m.full_name && <p className="text-xs text-gray-500">{m.email}</p>}</td>
                    <td className={tdClass}>
                      <div className="flex max-w-md flex-wrap gap-1">
                        {SECTIONS.filter((s) => m.sections.includes(s.scope)).map((s) => (
                          <Chip key={s.scope} tone={CAUTION.has(s.scope) ? 'amber' : 'blue'} title={s.caution}>{LABEL[s.scope]}</Chip>
                        ))}
                      </div>
                    </td>
                    <td className={tdClass}>{m.last_sign_in_at ? formatDate(m.last_sign_in_at) : 'Never'}</td>
                    <td className={tdClass}>{formatDate(m.created_at)}</td>
                    <td className={`${tdClass} text-right`}>
                      <Kebab label={`Actions for ${m.email}`} items={[
                        { label: 'Change sections', onSelect: () => setEdit({ email: m.email, sections: m.sections, existing: true }) },
                        { label: 'Remove access', danger: true, onSelect: () => setConfirm(m) },
                      ]} />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {edit && (
        <Modal wide title={edit.existing ? 'Change sections' : 'Add a manager'} onClose={() => setEdit(null)} footer={<>
          <span className="mr-auto text-xs text-gray-500">{edit.sections.length} of {SECTIONS.length} sections</span>
          <Button variant="secondary" onClick={() => setEdit(null)}>Cancel</Button>
          <Button onClick={submit} isLoading={saving} disabled={!edit.email.trim() || edit.sections.length === 0}>{edit.existing ? 'Save' : 'Add manager'}</Button>
        </>}>
          <label className={labelClass} htmlFor="mgr-email">Their Goself sign-in email</label>
          <input id="mgr-email" type="email" className={inputClass} value={edit.email} disabled={edit.existing} autoFocus
            onChange={(e) => setEdit({ ...edit, email: e.target.value })} placeholder="name@company.com" />
          <p className="mt-1 text-xs text-gray-500">They must have signed up already.</p>

          <div className="mt-5 space-y-5">
            {SECTION_GROUPS.map((group) => {
              const items = SECTIONS.filter((s) => s.group === group);
              const all = items.every((s) => edit.sections.includes(s.scope));
              return (
                <fieldset key={group}>
                  <div className="mb-2 flex items-center justify-between">
                    <legend className="text-xs font-bold uppercase tracking-wide text-gray-500">{group}</legend>
                    <button type="button" className="text-xs font-semibold text-blue-700 hover:underline" onClick={() => toggleGroup(group, !all)}>
                      {all ? 'Untick all' : 'Tick all'}
                    </button>
                  </div>
                  <div className="grid grid-cols-1 gap-2 md:grid-cols-2">
                    {items.map((s) => {
                      const on = edit.sections.includes(s.scope);
                      return (
                        <label key={s.scope} className={`flex cursor-pointer items-start gap-3 rounded-lg border p-3 text-sm ${on ? 'border-blue-500 bg-blue-50/50' : 'border-gray-200'}`}>
                          <input type="checkbox" className="mt-0.5 h-4 w-4" checked={on} onChange={(e) => toggle(s.scope, e.target.checked)} />
                          <span className="min-w-0">
                            <span className="font-semibold text-gray-900">{s.label}</span>
                            <span className="block text-xs text-gray-500">{s.hint}</span>
                            {s.caution && (
                              <span className="mt-1 flex items-start gap-1 text-xs font-medium text-amber-800">
                                <AlertTriangle className="mt-0.5 h-3 w-3 flex-none" />{s.caution}
                              </span>
                            )}
                          </span>
                        </label>
                      );
                    })}
                  </div>
                </fieldset>
              );
            })}
          </div>
          <p className="mt-5 rounded-lg bg-gray-50 p-3 text-xs text-gray-600">
            Listings, Employers, managers and anything outside BenefitX stay with Goself admins.
          </p>
        </Modal>
      )}

      {confirm && (
        <Modal title="Remove access?" onClose={() => setConfirm(null)} footer={<>
          <Button variant="secondary" onClick={() => setConfirm(null)}>Cancel</Button>
          <Button variant="danger" onClick={() => remove(confirm)}>Remove access</Button>
        </>}>
          <p className="text-sm text-gray-700">{confirm.email} will lose access to BenefitX straight away. Their Goself account and anything they added stay.</p>
        </Modal>
      )}
    </BenefitxLayout>
  );
}
