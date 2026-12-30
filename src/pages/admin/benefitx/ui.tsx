import { ReactNode, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { Link, useLocation } from 'react-router-dom';
import { MoreHorizontal, X, AlertTriangle, CheckCircle2 } from 'lucide-react';
import type { ListingStatus } from './benefitxApi';
import { STATUS_LABEL } from './benefitxApi';
import { managerMenu, useBenefitxAccess } from './managerAccess';

const TABS = [
  { label: 'Overview', path: '/admin/benefitx/overview' },
  { label: 'Listings', path: '/admin/benefitx/listings' },
  { label: 'Employers', path: '/admin/benefitx/employers' },
  { label: 'Employees', path: '/admin/benefitx/employees' },
  { label: 'Searches', path: '/admin/benefitx/searches' },
  { label: 'Referrals', path: '/admin/benefitx/referrals' },
  { label: 'Rewards', path: '/admin/benefitx/rewards' },
  { label: 'Gift cards', path: '/admin/benefitx/gift-cards' },
  { label: 'Gift store', path: '/admin/benefitx/gift-store' },
  { label: 'Deals', path: '/admin/benefitx/deals' },
  { label: 'Cards', path: '/admin/benefitx/cards' },
  { label: 'Card offers', path: '/admin/benefitx/card-offers' },
  { label: 'Brands', path: '/admin/benefitx/brands' },
  { label: 'Cashback', path: '/admin/benefitx/cashback' },
  { label: 'Enquiries', path: '/admin/benefitx/enquiries' },
];

export function BenefitxHeader({ title, subtitle, actions }: { title: string; subtitle: string; actions?: ReactNode }) {
  const { pathname } = useLocation();
  const { access } = useBenefitxAccess();
  // Managers only see the screens they may use.
  const tabs = access.admin ? TABS : managerMenu(access).map(({ label, path }) => ({ label, path }));
  return (
    <div className="mb-5">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="text-[11px] font-bold tracking-widest text-blue-600 uppercase">BenefitX</p>
          <h2 className="text-2xl font-bold text-gray-900">{title}</h2>
          <p className="text-sm text-gray-500 mt-0.5">{subtitle}</p>
        </div>
        {actions && <div className="flex flex-shrink-0 items-center gap-2">{actions}</div>}
      </div>
      <nav className="mt-4 flex gap-1 border-b border-gray-200" aria-label="BenefitX sections">
        {tabs.map((t) => {
          const active = pathname === t.path;
          return (
            <Link
              key={t.path}
              to={t.path}
              aria-current={active ? 'page' : undefined}
              className={`px-3 py-2 text-sm font-medium border-b-2 -mb-px transition-colors ${
                active ? 'border-blue-600 text-blue-700' : 'border-transparent text-gray-500 hover:text-gray-800'
              }`}
            >
              {t.label}
            </Link>
          );
        })}
      </nav>
    </div>
  );
}

type Tone = 'gray' | 'blue' | 'green' | 'amber' | 'red' | 'teal';

const TONES: Record<Tone, string> = {
  gray: 'bg-gray-100 text-gray-700',
  blue: 'bg-blue-50 text-blue-700',
  green: 'bg-green-50 text-green-700',
  amber: 'bg-amber-50 text-amber-800',
  red: 'bg-red-50 text-red-700',
  teal: 'bg-teal-50 text-teal-700',
};

export function Chip({ children, tone = 'gray', title }: { children: ReactNode; tone?: Tone; title?: string }) {
  return (
    <span title={title} className={`inline-flex items-center gap-1 whitespace-nowrap rounded-full px-2 py-0.5 text-[11px] font-medium ${TONES[tone]}`}>
      {children}
    </span>
  );
}

const STATUS_TONE: Record<ListingStatus, Tone> = {
  submitted: 'amber',
  approved: 'blue',
  live: 'green',
  paused: 'gray',
  rejected: 'red',
};

export function StatusBadge({ status }: { status: ListingStatus }) {
  return <Chip tone={STATUS_TONE[status]}>{STATUS_LABEL[status]}</Chip>;
}

export function Notice({ kind, children, onClose }: { kind: 'error' | 'success'; children: ReactNode; onClose?: () => void }) {
  const error = kind === 'error';
  return (
    <div
      role={error ? 'alert' : 'status'}
      className={`mb-4 flex items-start gap-2 rounded-lg border px-3 py-2 text-sm ${
        error ? 'border-red-200 bg-red-50 text-red-800' : 'border-green-200 bg-green-50 text-green-800'
      }`}
    >
      {error ? <AlertTriangle className="w-4 h-4 mt-0.5 flex-shrink-0" /> : <CheckCircle2 className="w-4 h-4 mt-0.5 flex-shrink-0" />}
      <div className="flex-1">{children}</div>
      {onClose && (
        <button onClick={onClose} aria-label="Dismiss" className="text-current opacity-60 hover:opacity-100">
          <X className="w-4 h-4" />
        </button>
      )}
    </div>
  );
}

export interface KebabItem {
  label: string;
  onSelect: () => void;
  danger?: boolean;
  disabled?: boolean;
  hint?: string;
}

/** Row actions menu. Rendered in a portal so table overflow never clips it. */
export function Kebab({ items, label }: { items: KebabItem[]; label: string }) {
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState<{ top: number; left: number } | null>(null);
  const btn = useRef<HTMLButtonElement>(null);
  const menu = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    if (!open || !btn.current) return;
    const r = btn.current.getBoundingClientRect();
    const width = 224;
    const height = menu.current?.offsetHeight ?? items.length * 36 + 8;
    const below = r.bottom + 4 + height <= window.innerHeight;
    setPos({
      top: below ? r.bottom + 4 : Math.max(8, r.top - 4 - height),
      left: Math.max(8, Math.min(r.right - width, window.innerWidth - width - 8)),
    });
  }, [open, items.length]);

  useEffect(() => {
    if (!open) return;
    const close = (e: Event) => {
      if (e instanceof KeyboardEvent) {
        if (e.key === 'Escape') { setOpen(false); btn.current?.focus(); }
        return;
      }
      const t = e.target as Node;
      if (menu.current?.contains(t) || btn.current?.contains(t)) return;
      setOpen(false);
    };
    const dismiss = () => setOpen(false);
    document.addEventListener('mousedown', close);
    document.addEventListener('keydown', close);
    window.addEventListener('scroll', dismiss, true);
    window.addEventListener('resize', dismiss);
    return () => {
      document.removeEventListener('mousedown', close);
      document.removeEventListener('keydown', close);
      window.removeEventListener('scroll', dismiss, true);
      window.removeEventListener('resize', dismiss);
    };
  }, [open]);

  if (items.length === 0) return null;

  return (
    <>
      <button
        ref={btn}
        type="button"
        aria-haspopup="menu"
        aria-expanded={open}
        aria-label={label}
        onClick={() => setOpen((v) => !v)}
        className="p-1.5 rounded-md text-gray-500 hover:bg-gray-100 hover:text-gray-900 focus:outline-none focus:ring-2 focus:ring-blue-500"
      >
        <MoreHorizontal className="w-4 h-4" />
      </button>
      {open &&
        createPortal(
          <div
            ref={menu}
            role="menu"
            style={{ position: 'fixed', top: pos?.top ?? -9999, left: pos?.left ?? -9999, width: 224 }}
            className="z-[70] rounded-lg border border-gray-200 bg-white py-1 shadow-lg"
          >
            {items.map((it) => (
              <button
                key={it.label}
                role="menuitem"
                type="button"
                disabled={it.disabled}
                title={it.disabled ? undefined : it.hint}
                onClick={() => { setOpen(false); it.onSelect(); }}
                className={`block w-full px-3 py-2 text-left text-sm disabled:cursor-not-allowed disabled:opacity-40 ${
                  it.danger ? 'text-red-600 hover:bg-red-50' : 'text-gray-700 hover:bg-gray-50'
                }`}
              >
                {it.label}
                {it.disabled && it.hint && <span className="block text-[11px] text-gray-500">{it.hint}</span>}
              </button>
            ))}
          </div>,
          document.body,
        )}
    </>
  );
}

export function Modal({
  title,
  onClose,
  children,
  footer,
  wide,
}: {
  title: string;
  onClose: () => void;
  children: ReactNode;
  footer?: ReactNode;
  wide?: boolean;
}) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose(); };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [onClose]);

  return createPortal(
    <div className="fixed inset-0 z-[60] flex items-center justify-center p-4">
      <div className="absolute inset-0 bg-gray-900/40" onClick={onClose} aria-hidden="true" />
      <div
        role="dialog"
        aria-modal="true"
        aria-label={title}
        className={`relative flex max-h-[90vh] w-full flex-col rounded-xl bg-white shadow-xl ${wide ? 'max-w-3xl' : 'max-w-lg'}`}
      >
        <div className="flex items-center justify-between border-b border-gray-200 px-5 py-3">
          <h3 className="text-base font-bold text-gray-900">{title}</h3>
          <button onClick={onClose} aria-label="Close" className="rounded-md p-1 text-gray-400 hover:bg-gray-100 hover:text-gray-700">
            <X className="w-5 h-5" />
          </button>
        </div>
        <div className="flex-1 overflow-y-auto px-5 py-4">{children}</div>
        {footer && <div className="flex items-center justify-end gap-2 border-t border-gray-200 px-5 py-3">{footer}</div>}
      </div>
    </div>,
    document.body,
  );
}

export function EmptyState({ title, body, action }: { title: string; body: string; action?: ReactNode }) {
  return (
    <div className="px-6 py-12 text-center">
      <p className="text-sm font-semibold text-gray-900">{title}</p>
      <p className="mx-auto mt-1 max-w-md text-sm text-gray-500">{body}</p>
      {action && <div className="mt-4 flex justify-center">{action}</div>}
    </div>
  );
}

export const inputClass =
  'w-full rounded-lg border border-gray-300 px-3 py-2 text-sm focus:border-blue-500 focus:outline-none focus:ring-2 focus:ring-blue-500/30';
export const labelClass = 'block text-xs font-semibold text-gray-700 mb-1';
export const thClass = 'px-4 py-2.5 text-left text-[11px] font-semibold uppercase tracking-wide text-gray-500';
export const tdClass = 'px-4 py-3 align-top text-sm text-gray-700';
