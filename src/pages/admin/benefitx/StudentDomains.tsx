import { useCallback, useEffect, useState } from 'react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { fetchStudentDomains, removeStudentDomain, saveStudentDomain, formatDate, type StudentOverview } from './benefitxApi';
import { Chip, Kebab, Notice, inputClass, labelClass, tdClass, thClass } from './ui';

const DOMAIN = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/;

/** Students: who counts as a student, and the colleges added by hand. */
export function StudentDomains() {
  const [data, setData] = useState<StudentOverview | null>(null);
  const [domain, setDomain] = useState('');
  const [name, setName] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');

  const load = useCallback(async () => {
    try { setData(await fetchStudentDomains()); } catch (e) { setError((e as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const add = async () => {
    const d = domain.trim().toLowerCase().replace(/^.*@/, '');
    if (!DOMAIN.test(d)) { setError('Enter a domain such as college.in'); return; }
    if (name.trim().length < 2) { setError('Enter the college name.'); return; }
    setBusy(true); setError(''); setSuccess('');
    try { await saveStudentDomain(d, name.trim()); setDomain(''); setName(''); await load(); setSuccess(`${d} now counts as a college email.`); }
    catch (e) { setError((e as Error).message); }
    finally { setBusy(false); }
  };
  const remove = async (d: string) => {
    if (!window.confirm(`Stop treating ${d} as a college email? People on it lose access to student offers.`)) return;
    setError(''); setSuccess('');
    try { await removeStudentDomain(d); await load(); setSuccess(`${d} removed.`); } catch (e) { setError((e as Error).message); }
  };

  return (
    <Card padding="none" className="mt-6">
      <div className="border-b border-gray-100 px-4 py-3">
        <h3 className="text-sm font-semibold text-gray-900">Students</h3>
        <p className="text-xs text-gray-500">
          Emails ending <b>.ac.in</b>, <b>.edu.in</b> or <b>.edu</b> count as college emails automatically. Add colleges that use other domains here.
          A domain that belongs to an employer above always counts as work. Student offers are hidden from employees, and employee offers from students.
        </p>
        {data && (
          <div className="mt-2 flex flex-wrap gap-1">
            <Chip tone="teal">{data.students_verified} verified students</Chip>
            <Chip tone="blue">{data.student_offers_live} live student offers</Chip>
          </div>
        )}
      </div>
      <div className="px-4 py-3">
        {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
        {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
        <div className="flex flex-wrap items-end gap-2">
          <div><label className={labelClass} htmlFor="sd-domain">College email domain</label><input id="sd-domain" className={inputClass} value={domain} onChange={(e) => setDomain(e.target.value)} placeholder="college.in" /></div>
          <div className="min-w-[14rem] flex-1"><label className={labelClass} htmlFor="sd-name">College name</label><input id="sd-name" className={inputClass} maxLength={120} value={name} onChange={(e) => setName(e.target.value)} /></div>
          <Button size="sm" disabled={busy} onClick={add}>{busy ? 'Adding…' : 'Add college'}</Button>
        </div>
      </div>
      {data && data.domains.length > 0 && (
        <div className="overflow-x-auto">
          <table className="min-w-full divide-y divide-gray-200">
            <thead className="bg-gray-50"><tr><th className={thClass}>College</th><th className={thClass}>Domain</th><th className={`${thClass} text-right`}>Students</th><th className={thClass}><span className="sr-only">Actions</span></th></tr></thead>
            <tbody className="divide-y divide-gray-100">
              {data.domains.map((d) => (
                <tr key={d.domain}>
                  <td className={tdClass}><p className="font-medium text-gray-900">{d.institution}</p><p className="text-xs text-gray-500">Added {formatDate(d.created_at)}</p></td>
                  <td className={tdClass}><Chip>{d.domain}</Chip></td>
                  <td className={`${tdClass} text-right`}>{d.students}</td>
                  <td className={`${tdClass} text-right`}><Kebab label={`Actions for ${d.domain}`} items={[{ label: 'Remove', danger: true, onSelect: () => remove(d.domain) }]} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Card>
  );
}
