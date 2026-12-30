import { useCallback, useEffect, useMemo, useState } from 'react';
import { Button } from '../../../components/ui/Button';
import { Card } from '../../../components/ui/Card';
import { BenefitxLayout } from './managerAccess';
import { supabase } from '../../../lib/supabase';
import { CATEGORIES, CATEGORY_LABEL, type Category } from './benefitxApi';
import { BenefitxHeader, Chip, EmptyState, Kebab, Modal, Notice, inputClass, labelClass, tdClass, thClass, type KebabItem } from './ui';

// The benefitx_gs_* tables and functions are newer than the generated database types.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const db = supabase as any;

type PayWith = 'both' | 'points' | 'money';
interface Product {
  id: string; slug: string; brand: string; category: Category; about: string | null; how_to_use: string | null; terms: string | null;
  validity_months: number | null; pay_with: PayWith; max_points_pct: number | null; per_member_month: number; is_active: boolean;
}
interface Value { id: string; product_id: string; face_value: number; price: number; is_active: boolean }
interface Rules { open: boolean; money_on: boolean; points_per_rupee: number; max_points_pct: number; month_cap: number }
interface Stock { in_stock: number; held: number; sold: number; removed: number; ending_soon: number }
type OrderStatus = 'awaiting_payment' | 'delivered' | 'expired' | 'cancelled' | 'refund_due' | 'refunded';
interface Order {
  id: string; created_at: string; email: string; brand: string; face_value: number; price: number; points_used: number; amount_due: number;
  status: OrderStatus; pay_ref: string | null; payment_id: string | null; note: string | null;
}
interface Report {
  rules: Rules; stock: Record<string, Stock>; orders: Order[];
  totals: { delivered: number; delivered_30d: number; money: number; points: number; face_value: number; refund_due: number; awaiting: number };
}

const PAY: Record<PayWith, string> = { both: 'Points, money or a mix', points: 'Points only', money: 'Money only' };
const ORDER: Record<OrderStatus, { label: string; tone: 'amber' | 'green' | 'gray' | 'red' | 'blue' }> = {
  awaiting_payment: { label: 'Waiting for payment', tone: 'amber' },
  delivered: { label: 'Delivered', tone: 'green' },
  expired: { label: 'Not paid in time', tone: 'gray' },
  cancelled: { label: 'Cancelled', tone: 'gray' },
  refund_due: { label: 'Paid, needs a refund', tone: 'red' },
  refunded: { label: 'Refunded', tone: 'blue' },
};
const n = (v: number | null | undefined) => (v ?? 0).toLocaleString('en-IN');
const rs = (v: number | null | undefined) => `₹${n(v)}`;
const when = (d: string) => new Date(d).toLocaleString('en-IN', { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' });
const slugify = (s: string) => s.toLowerCase().replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 60);
const text = (v: string) => v.trim() || null;
const whole = (v: string) => (/^\d+$/.test(v.trim()) ? Number(v.trim()) : NaN);
const CODE_OK = /^[A-Za-z0-9][A-Za-z0-9-]{3,63}$/;
const PIN_OK = /^[A-Za-z0-9]{0,32}$/;

function check(error: { message?: string; code?: string } | null) {
  if (!error) return;
  if (error.code === '23505') throw new Error('That already exists. Each gift card name and each card value is used once.');
  if (error.code === '23503') throw new Error('This has orders or codes, so it cannot be deleted. Hide it instead.');
  throw new Error(error.message || 'Something went wrong');
}

function Stat({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <Card padding="sm">
      <p className="text-xs font-medium text-gray-500">{label}</p>
      <p className="mt-1 text-2xl font-bold text-gray-900">{value}</p>
      {sub && <p className="mt-0.5 text-xs text-gray-500">{sub}</p>}
    </Card>
  );
}

function Check({ label, help, checked, onChange }: { label: string; help: string; checked: boolean; onChange: (v: boolean) => void }) {
  return (
    <label className="flex items-start gap-2 text-sm text-gray-700">
      <input type="checkbox" className="mt-1" checked={checked} onChange={(e) => onChange(e.target.checked)} />
      <span><b>{label}</b><br /><span className="text-xs text-gray-500">{help}</span></span>
    </label>
  );
}

function RulesModal({ rules, onClose, onSave }: { rules: Rules; onClose: () => void; onSave: (r: Rules) => Promise<void> }) {
  const [open, setOpen] = useState(rules.open);
  const [money, setMoney] = useState(rules.money_on);
  const [ppr, setPpr] = useState(String(rules.points_per_rupee));
  const [pct, setPct] = useState(String(rules.max_points_pct));
  const [cap, setCap] = useState(String(rules.month_cap));
  const [busy, setBusy] = useState(false);
  const v = { ppr: whole(ppr), pct: whole(pct), cap: whole(cap) };
  const valid = v.ppr >= 1 && v.ppr <= 10000 && v.pct >= 0 && v.pct <= 100 && v.cap >= 100 && v.cap <= 1000000;
  return (
    <Modal title="Gift store rules" onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={!valid || busy} onClick={async () => { setBusy(true); await onSave({ open, money_on: money, points_per_rupee: v.ppr, max_points_pct: v.pct, month_cap: v.cap }); setBusy(false); }}>{busy ? 'Saving…' : 'Save rules'}</Button>
      </>}>
      <div className="space-y-4">
        <Check label="Store is open" help="When off, the store pages show nothing and nobody can buy." checked={open} onChange={setOpen} />
        <Check label="Accept money payments" help="Card, UPI and net banking through Razorpay. The website also needs its Razorpay keys. Until both are in place, people pay with points only, and cards that points alone cannot pay for are not shown." checked={money} onChange={setMoney} />
        <div>
          <label className={labelClass} htmlFor="gs-ppr">Points that equal ₹1</label>
          <input id="gs-ppr" className={inputClass} inputMode="numeric" value={ppr} onChange={(e) => setPpr(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">{v.ppr >= 1 ? `A ₹500 card paid fully in points costs ${n(500 * v.ppr)} points.` : 'A whole number from 1 to 10,000.'}</p>
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-pct">Most of a price that points may cover (%)</label>
          <input id="gs-pct" className={inputClass} inputMode="numeric" value={pct} onChange={(e) => setPct(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">{v.pct >= 0 && v.pct <= 100 ? (v.pct === 100 ? 'A card can be bought with points alone.' : v.pct === 0 ? 'Points cannot be used unless a gift card sets its own share.' : `On a ₹500 price, points cover up to ₹${n(Math.floor(500 * v.pct / 100))}; the rest is paid in money.`) : '0 to 100.'} Each gift card can set its own share.</p>
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-cap">Most one person can buy in a month (₹ of card value)</label>
          <input id="gs-cap" className={inputClass} inputMode="numeric" value={cap} onChange={(e) => setCap(e.target.value)} />
          <p className="mt-1 text-xs text-gray-500">Limits resale and misuse. ₹100 to ₹10,00,000.</p>
        </div>
      </div>
    </Modal>
  );
}

type ProductInput = Omit<Product, 'id' | 'is_active'>;
function ProductModal({ product, rules, onClose, onSave }: { product: Product | null; rules: Rules; onClose: () => void; onSave: (v: ProductInput) => Promise<void> }) {
  const [brand, setBrand] = useState(product?.brand ?? '');
  const [category, setCategory] = useState<Category>(product?.category ?? 'shopping');
  const [about, setAbout] = useState(product?.about ?? '');
  const [how, setHow] = useState(product?.how_to_use ?? '');
  const [terms, setTerms] = useState(product?.terms ?? '');
  const [validity, setValidity] = useState(product?.validity_months ? String(product.validity_months) : '');
  const [payWith, setPayWith] = useState<PayWith>(product?.pay_with ?? 'both');
  const [pct, setPct] = useState(product?.max_points_pct == null ? '' : String(product.max_points_pct));
  const [perMonth, setPerMonth] = useState(String(product?.per_member_month ?? 5));
  const [busy, setBusy] = useState(false);
  const slug = product?.slug ?? slugify(brand);
  const vv = validity.trim() === '' ? null : whole(validity);
  const pp = pct.trim() === '' ? null : whole(pct);
  const pm = whole(perMonth);
  const valid = brand.trim().length >= 2 && slug.length > 0 && (vv === null || (vv >= 1 && vv <= 120)) && (pp === null || (pp >= 0 && pp <= 100)) && pm >= 1 && pm <= 100;
  return (
    <Modal title={product ? `Edit ${product.brand}` : 'Add a gift card'} onClose={onClose} wide
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={!valid || busy} onClick={async () => {
          setBusy(true);
          await onSave({ slug, brand: brand.trim(), category, about: text(about), how_to_use: text(how), terms: text(terms), validity_months: vv, pay_with: payWith, max_points_pct: payWith === 'both' ? pp : null, per_member_month: pm });
          setBusy(false);
        }}>{busy ? 'Saving…' : 'Save'}</Button>
      </>}>
      <div className="grid gap-4 sm:grid-cols-2">
        <div>
          <label className={labelClass} htmlFor="gs-brand">Brand</label>
          <input id="gs-brand" className={inputClass} maxLength={80} value={brand} onChange={(e) => setBrand(e.target.value)} placeholder="e.g. the brand the card is for" />
          {slug && <p className="mt-1 text-xs text-gray-500">Page: /gift-cards/store/{slug}</p>}
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-cat">Category</label>
          <select id="gs-cat" className={inputClass} value={category} onChange={(e) => setCategory(e.target.value as Category)}>
            {CATEGORIES.map((c) => <option key={c} value={c}>{CATEGORY_LABEL[c]}</option>)}
          </select>
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="gs-about">About this card (optional)</label>
          <textarea id="gs-about" className={`${inputClass} h-16`} maxLength={400} value={about} onChange={(e) => setAbout(e.target.value)} placeholder="Where it can be used, in one or two sentences." />
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="gs-how">How to use it (optional)</label>
          <textarea id="gs-how" className={`${inputClass} h-20`} maxLength={600} value={how} onChange={(e) => setHow(e.target.value)} placeholder="Shown to the buyer next to their code, e.g. where to enter the code and PIN." />
        </div>
        <div className="sm:col-span-2">
          <label className={labelClass} htmlFor="gs-terms">Terms (optional)</label>
          <textarea id="gs-terms" className={`${inputClass} h-20`} maxLength={800} value={terms} onChange={(e) => setTerms(e.target.value)} placeholder="The brand's main conditions: no cash back, cannot be combined, and so on." />
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-valid">Valid for (months, optional)</label>
          <input id="gs-valid" className={inputClass} inputMode="numeric" value={validity} onChange={(e) => setValidity(e.target.value)} placeholder="e.g. 12" />
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-pm">Most cards one person can buy in a month</label>
          <input id="gs-pm" className={inputClass} inputMode="numeric" value={perMonth} onChange={(e) => setPerMonth(e.target.value)} />
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-pay">How people can pay</label>
          <select id="gs-pay" className={inputClass} value={payWith} onChange={(e) => setPayWith(e.target.value as PayWith)}>
            {(Object.keys(PAY) as PayWith[]).map((k) => <option key={k} value={k}>{PAY[k]}</option>)}
          </select>
        </div>
        {payWith === 'both' && (
          <div>
            <label className={labelClass} htmlFor="gs-ppct">Most of the price points may cover (%)</label>
            <input id="gs-ppct" className={inputClass} inputMode="numeric" value={pct} onChange={(e) => setPct(e.target.value)} placeholder={`Store rule: ${rules.max_points_pct}%`} />
            <p className="mt-1 text-xs text-gray-500">Leave empty to follow the store rule.</p>
          </div>
        )}
      </div>
    </Modal>
  );
}

function ValueModal({ product, value, rules, onClose, onSave }: { product: Product; value: Value | null; rules: Rules; onClose: () => void; onSave: (face: number, price: number) => Promise<void> }) {
  const [face, setFace] = useState(value ? String(value.face_value) : '');
  const [price, setPrice] = useState(value ? String(value.price) : '');
  const [busy, setBusy] = useState(false);
  const f = whole(face), p = whole(price);
  const valid = f >= 10 && f <= 100000 && p >= 1 && p <= f;
  return (
    <Modal title={value ? `Edit ${product.brand} ${rs(value.face_value)}` : `Add a card value: ${product.brand}`} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={!valid || busy} onClick={async () => { setBusy(true); await onSave(f, p); setBusy(false); }}>{busy ? 'Saving…' : 'Save'}</Button>
      </>}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="gs-face">Card value (₹)</label>
          <input id="gs-face" className={inputClass} inputMode="numeric" value={face} disabled={!!value} onChange={(e) => setFace(e.target.value)} placeholder="e.g. 500" />
          {value && <p className="mt-1 text-xs text-gray-500">The card value cannot change once added, because codes belong to it.</p>}
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-price">Our price (₹)</label>
          <input id="gs-price" className={inputClass} inputMode="numeric" value={price} onChange={(e) => setPrice(e.target.value)} placeholder="e.g. 480" />
          <p className="mt-1 text-xs text-gray-500">
            {valid ? `${f > p ? `${(((f - p) / f) * 100).toFixed(1).replace(/\.0$/, '')}% off. ` : 'Sold at face value. '}In points alone: ${n(p * rules.points_per_rupee)} points.` : 'A whole number of rupees, not more than the card value.'}
          </p>
        </div>
      </div>
    </Modal>
  );
}

function CodesModal({ title, onClose, onSave }: { title: string; onClose: () => void; onSave: (codes: { code: string; pin?: string }[], expires: string | null) => Promise<void> }) {
  const [raw, setRaw] = useState('');
  const [expires, setExpires] = useState('');
  const [busy, setBusy] = useState(false);
  const rows = useMemo(() => raw.split(/\r?\n/).map((l) => l.trim()).filter(Boolean).map((l) => {
    const [code = '', pin = ''] = l.split(/[,;\t]/).map((x) => x.trim());
    return { code, pin, ok: CODE_OK.test(code) && PIN_OK.test(pin) };
  }), [raw]);
  const good = useMemo(() => { const seen = new Set<string>(); return rows.filter((r) => r.ok && !seen.has(r.code) && seen.add(r.code)); }, [rows]);
  const bad = rows.filter((r) => !r.ok).length;
  const minDate = new Date(Date.now() + 8 * 86400000).toISOString().slice(0, 10);
  const dateOk = !expires || expires >= minDate;
  const onFile = async (f: File | undefined) => {
    if (!f) return;
    if (f.size > 300_000) { setRaw(''); return; }
    setRaw(await f.text());
  };
  return (
    <Modal title={title} onClose={onClose} wide
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button disabled={busy || good.length === 0 || rows.length > 2000 || !dateOk} onClick={async () => { setBusy(true); await onSave(good.map((r) => (r.pin ? { code: r.code, pin: r.pin } : { code: r.code })), expires || null); setBusy(false); }}>
          {busy ? 'Adding…' : `Add ${n(good.length)} ${good.length === 1 ? 'code' : 'codes'}`}
        </Button>
      </>}>
      <div className="space-y-4">
        <div>
          <label className={labelClass} htmlFor="gs-codes">Gift card codes</label>
          <textarea id="gs-codes" className={`${inputClass} h-44 font-mono text-xs`} value={raw} onChange={(e) => setRaw(e.target.value)} spellCheck={false} placeholder={'One card per line. Add the PIN after a comma if the card has one.\nABCD-1234-EFGH-5678,123456\nABCD-1234-EFGH-9012,654321'} />
          <p className="mt-1 text-xs text-gray-500">Code: letters, numbers and dashes, 4 to 64 characters. PIN: letters and numbers. Up to 2,000 at a time. Or choose a CSV or text file: <input type="file" accept=".txt,.csv,text/plain,text/csv" className="text-xs" onChange={(e) => onFile(e.target.files?.[0])} /></p>
        </div>
        <div className="flex flex-wrap gap-1">
          <Chip tone={good.length ? 'green' : 'gray'}>{n(good.length)} ready to add</Chip>
          {rows.length - bad - good.length > 0 && <Chip>{n(rows.length - bad - good.length)} repeated</Chip>}
          {bad > 0 && <Chip tone="red">{n(bad)} not valid, will be skipped</Chip>}
          {rows.length > 2000 && <Chip tone="red">More than 2,000: split the list</Chip>}
        </div>
        <div>
          <label className={labelClass} htmlFor="gs-codes-exp">These cards expire on (optional)</label>
          <input id="gs-codes-exp" type="date" className={inputClass} min={minDate} value={expires} onChange={(e) => setExpires(e.target.value)} />
          <p className={`mt-1 text-xs ${dateOk ? 'text-gray-500' : 'text-red-700'}`}>Must be more than a week away. A card stops being sold a week before it expires.</p>
        </div>
        <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-800">Codes go in one way. Nobody can read them back on this screen: a code is shown only to the person who buys it. Keep the supplier&apos;s file somewhere safe.</p>
      </div>
    </Modal>
  );
}

function NoteModal({ title, body, action, onClose, onConfirm }: { title: string; body: string; action: string; onClose: () => void; onConfirm: (note: string) => Promise<void> }) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={title} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button variant="danger" disabled={busy || note.trim().length < 3} onClick={async () => { setBusy(true); await onConfirm(note.trim()); setBusy(false); }}>{busy ? 'Working…' : action}</Button>
      </>}>
      <div className="space-y-3">
        <p className="text-sm text-gray-700">{body}</p>
        <div>
          <label className={labelClass} htmlFor="gs-note">Note</label>
          <input id="gs-note" className={inputClass} maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Refunded ₹480 in Razorpay on 22 Dec" />
        </div>
      </div>
    </Modal>
  );
}

function ConfirmModal({ title, body, action, onClose, onConfirm }: { title: string; body: string; action: string; onClose: () => void; onConfirm: () => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  return (
    <Modal title={title} onClose={onClose}
      footer={<>
        <Button variant="secondary" onClick={onClose}>Cancel</Button>
        <Button variant="danger" disabled={busy} onClick={async () => { setBusy(true); await onConfirm(); setBusy(false); }}>{busy ? 'Working…' : action}</Button>
      </>}>
      <p className="text-sm text-gray-700">{body}</p>
    </Modal>
  );
}

type Dialog =
  | { kind: 'rules' }
  | { kind: 'product'; product: Product | null }
  | { kind: 'value'; product: Product; value: Value | null }
  | { kind: 'codes'; product: Product; value: Value }
  | { kind: 'refund'; order: Order }
  | { kind: 'confirm'; title: string; body: string; action: string; done: string; work: () => Promise<{ error: { message?: string; code?: string } | null }> };

const NO_STOCK: Stock = { in_stock: 0, held: 0, sold: 0, removed: 0, ending_soon: 0 };

export function BenefitxGiftStore() {
  const [products, setProducts] = useState<Product[]>([]);
  const [values, setValues] = useState<Value[]>([]);
  const [report, setReport] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [dialog, setDialog] = useState<Dialog | null>(null);

  const load = useCallback(async () => {
    try {
      const [p, v, r] = await Promise.all([
        db.from('benefitx_gs_products').select('*').order('brand'),
        db.from('benefitx_gs_denoms').select('id,product_id,face_value,price,is_active').order('face_value'),
        db.rpc('benefitx_admin_gs_report'),
      ]);
      check(p.error); check(v.error); check(r.error);
      setProducts(p.data || []); setValues(v.data || []); setReport(r.data as Report);
    } catch (e) { setError((e as Error).message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const run = async (done: string, work: () => Promise<{ error: { message?: string; code?: string } | null }>) => {
    setError(''); setSuccess('');
    try { check((await work()).error); await load(); setSuccess(done); setDialog(null); }
    catch (e) { setError((e as Error).message); }
  };

  const rules = report?.rules;
  const stockOf = (id: string) => report?.stock[id] ?? NO_STOCK;
  const sellable = products.filter((p) => p.is_active && values.some((v) => v.product_id === p.id && v.is_active && stockOf(v.id).in_stock > 0)).length;
  const emptyValues = values.filter((v) => v.is_active && products.find((p) => p.id === v.product_id)?.is_active && stockOf(v.id).in_stock === 0).length;

  const productActions = (p: Product): KebabItem[] => [
    { label: 'Add a card value…', onSelect: () => setDialog({ kind: 'value', product: p, value: null }) },
    { label: 'Edit…', onSelect: () => setDialog({ kind: 'product', product: p }) },
    { label: p.is_active ? 'Hide from the store' : 'Show in the store', onSelect: () => run(p.is_active ? `${p.brand} hidden.` : `${p.brand} is back in the store.`, () => db.from('benefitx_gs_products').update({ is_active: !p.is_active }).eq('id', p.id)) },
    { label: 'Delete…', danger: true, onSelect: () => setDialog({ kind: 'confirm', title: `Delete ${p.brand}`, action: 'Delete', done: `${p.brand} deleted.`,
      body: 'This removes the gift card and its card values. It works only if nothing was ever sold and no codes were added; otherwise hide it.',
      work: () => db.from('benefitx_gs_products').delete().eq('id', p.id) }) },
  ];
  const valueActions = (p: Product, v: Value): KebabItem[] => {
    const s = stockOf(v.id);
    return [
      { label: 'Add codes…', onSelect: () => setDialog({ kind: 'codes', product: p, value: v }) },
      { label: 'Edit price…', onSelect: () => setDialog({ kind: 'value', product: p, value: v }) },
      { label: v.is_active ? 'Stop selling this value' : 'Sell this value again', onSelect: () => run(v.is_active ? 'No longer sold.' : 'On sale again.', () => db.from('benefitx_gs_denoms').update({ is_active: !v.is_active }).eq('id', v.id)) },
      ...(s.in_stock + s.ending_soon > 0 ? [{ label: 'Remove unsold codes…', danger: true, onSelect: () => setDialog({ kind: 'confirm', title: `Remove unsold ${p.brand} ${rs(v.face_value)} codes`, action: 'Remove codes', done: 'Unsold codes removed.',
        body: 'Every unsold code of this card value is taken off the shelf and cannot be sold. Use this when a supplier recalls a batch. Sold cards are not affected. This cannot be undone.',
        work: () => db.rpc('benefitx_admin_gs_void_stock', { p_value: v.id }) }) }] : []),
      { label: 'Delete…', danger: true, onSelect: () => setDialog({ kind: 'confirm', title: `Delete ${p.brand} ${rs(v.face_value)}`, action: 'Delete', done: 'Card value deleted.',
        body: 'Works only if no codes were ever added for this value. Otherwise stop selling it.', work: () => db.from('benefitx_gs_denoms').delete().eq('id', v.id) }) },
    ];
  };

  return (
    <BenefitxLayout>
      <BenefitxHeader
        title="Gift store"
        subtitle="Gift cards BenefitX sells itself. Verified employees pay with points, money or a mix, under the rules you set. You add the codes; each code is shown only to the person who buys it."
        actions={<>
          <Button variant="secondary" disabled={!rules} onClick={() => setDialog({ kind: 'rules' })}>Rules</Button>
          <Button disabled={!rules} onClick={() => setDialog({ kind: 'product', product: null })}>Add gift card</Button>
        </>}
      />
      {error && <Notice kind="error" onClose={() => setError('')}>{error}</Notice>}
      {success && <Notice kind="success" onClose={() => setSuccess('')}>{success}</Notice>}
      {!report || !rules ? (!error && <p className="text-sm text-gray-500">Loading…</p>) : (
        <>
          {!rules.open && <Notice kind="error">The store is closed, so nothing shows on the website. Open it under Rules once gift cards and codes are in.</Notice>}
          {report.totals.refund_due > 0 && <Notice kind="error">{n(report.totals.refund_due)} {report.totals.refund_due === 1 ? 'order was' : 'orders were'} paid but could not be delivered. Refund the payment in Razorpay, then mark the order as refunded below.</Notice>}
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat label="Cards delivered" value={n(report.totals.delivered)} sub={`${n(report.totals.delivered_30d)} in the last 30 days, ${rs(report.totals.face_value)} of card value`} />
            <Stat label="Money taken" value={rs(report.totals.money)} sub={rules.money_on ? 'Through Razorpay' : 'Money payments are off'} />
            <Stat label="Points used" value={n(report.totals.points)} sub={`${n(rules.points_per_rupee)} ${rules.points_per_rupee === 1 ? 'point' : 'points'} = ₹1`} />
            <Stat label="On sale" value={n(sellable)} sub={`${n(emptyValues)} card ${emptyValues === 1 ? 'value has' : 'values have'} no codes`} />
          </div>
          <div className="mt-3 flex flex-wrap gap-1">
            <Chip tone={rules.open ? 'green' : 'red'}>{rules.open ? 'Store open' : 'Store closed'}</Chip>
            <Chip tone={rules.money_on ? 'green' : 'gray'}>{rules.money_on ? 'Money payments on' : 'Points only for now'}</Chip>
            <Chip>Points cover up to {rules.max_points_pct}% of a price</Chip>
            <Chip>Up to {rs(rules.month_cap)} a person each month</Chip>
          </div>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Gift cards</h3>
              <p className="text-xs text-gray-500">Add a gift card, then its card values, then codes for each value. A value with no codes shows as out of stock.</p>
            </div>
            {products.length === 0 ? (
              <EmptyState title="No gift cards yet" body="Add the first gift card you have codes for." action={<Button onClick={() => setDialog({ kind: 'product', product: null })}>Add gift card</Button>} />
            ) : products.map((p) => {
              const vs = values.filter((v) => v.product_id === p.id);
              const cap = p.pay_with === 'both' ? (p.max_points_pct ?? rules.max_points_pct) : null;
              return (
                <div key={p.id} className="border-b border-gray-100 last:border-b-0">
                  <div className="flex flex-wrap items-center justify-between gap-2 bg-gray-50 px-4 py-2.5">
                    <div className="flex flex-wrap items-center gap-1">
                      <span className="mr-1 text-sm font-semibold text-gray-900">{p.brand}</span>
                      {!p.is_active && <Chip tone="red">Hidden</Chip>}
                      {p.is_active && !rules.money_on && (p.pay_with === 'money' || (cap !== null && cap < 100)) && <Chip tone="amber" title="Points alone cannot pay for this card, so the website hides it until money payments are on.">Not shown until money payments are on</Chip>}
                      <Chip>{CATEGORY_LABEL[p.category]}</Chip>
                      <Chip tone="teal">{PAY[p.pay_with]}</Chip>
                      {cap !== null && <Chip title={p.max_points_pct == null ? 'Follows the store rule' : 'Set for this gift card'}>Points up to {cap}%</Chip>}
                      <Chip>{p.per_member_month} a person each month</Chip>
                      {p.validity_months && <Chip>Valid {p.validity_months} months</Chip>}
                    </div>
                    <Kebab label={`Actions for ${p.brand}`} items={productActions(p)} />
                  </div>
                  {vs.length === 0 ? <p className="px-4 py-3 text-sm text-gray-500">No card values yet. Use the menu to add one.</p> : (
                    <div className="overflow-x-auto">
                      <table className="min-w-full divide-y divide-gray-200">
                        <thead><tr>
                          <th className={thClass}>Card value</th><th className={thClass}>Our price</th><th className={thClass}>Codes</th>
                          <th className={`${thClass} text-right`}>Sold</th><th className={thClass}><span className="sr-only">Actions</span></th>
                        </tr></thead>
                        <tbody className="divide-y divide-gray-100">
                          {vs.map((v) => {
                            const s = stockOf(v.id);
                            return (
                              <tr key={v.id}>
                                <td className={tdClass}><span className="font-medium text-gray-900">{rs(v.face_value)}</span>{!v.is_active && <span className="ml-2"><Chip tone="red">Not sold</Chip></span>}</td>
                                <td className={tdClass}>{rs(v.price)}{v.price < v.face_value && <span className="ml-2 text-xs text-gray-500">{(((v.face_value - v.price) / v.face_value) * 100).toFixed(1).replace(/\.0$/, '')}% off</span>}
                                  {(p.pay_with === 'points' || (cap !== null && cap >= 100)) && <div className="text-xs text-gray-500">or {n(v.price * rules.points_per_rupee)} points</div>}</td>
                                <td className={tdClass}>
                                  <div className="flex flex-wrap gap-1">
                                    <Chip tone={s.in_stock === 0 ? 'red' : s.in_stock < 5 ? 'amber' : 'green'}>{s.in_stock === 0 ? 'Out of stock' : `${n(s.in_stock)} in stock`}</Chip>
                                    {s.held > 0 && <Chip tone="amber" title="Held for someone who is paying right now.">{n(s.held)} held</Chip>}
                                    {s.ending_soon > 0 && <Chip tone="amber" title="Unsold codes that expire within 30 days. A code is not sold in its last week.">{n(s.ending_soon)} expiring soon</Chip>}
                                    {s.removed > 0 && <Chip>{n(s.removed)} removed</Chip>}
                                  </div>
                                </td>
                                <td className={`${tdClass} text-right`}>{n(s.sold)}</td>
                                <td className={`${tdClass} text-right`}><Kebab label={`Actions for ${p.brand} ${rs(v.face_value)}`} items={valueActions(p, v)} /></td>
                              </tr>
                            );
                          })}
                        </tbody>
                      </table>
                    </div>
                  )}
                </div>
              );
            })}
          </Card>

          <Card padding="none" className="mt-5">
            <div className="border-b border-gray-100 px-4 py-3">
              <h3 className="text-sm font-semibold text-gray-900">Orders</h3>
              <p className="text-xs text-gray-500">The latest 300. Orders that need a refund are listed first. Codes are never shown here.</p>
            </div>
            {report.orders.length === 0 ? <EmptyState title="No orders yet" body="Orders appear here as soon as someone starts a purchase." /> : (
              <div className="overflow-x-auto">
                <table className="min-w-full divide-y divide-gray-200">
                  <thead className="bg-gray-50"><tr>
                    <th className={thClass}>When</th><th className={thClass}>Who</th><th className={thClass}>Card</th><th className={thClass}>Paid with</th>
                    <th className={thClass}>Status</th><th className={thClass}><span className="sr-only">Actions</span></th>
                  </tr></thead>
                  <tbody className="divide-y divide-gray-100">
                    {report.orders.map((o) => (
                      <tr key={o.id}>
                        <td className={`${tdClass} whitespace-nowrap`}>{when(o.created_at)}</td>
                        <td className={tdClass}>{o.email}</td>
                        <td className={tdClass}><span className="font-medium text-gray-900">{o.brand} {rs(o.face_value)}</span><div className="text-xs text-gray-500">Price {rs(o.price)}</div></td>
                        <td className={tdClass}>
                          {o.status === 'cancelled' || o.status === 'expired' || o.status === 'awaiting_payment' ? (
                            <span className="text-xs text-gray-500">{[o.amount_due > 0 ? `${rs(o.amount_due)} money` : '', o.points_used > 0 ? `${n(o.points_used)} points` : ''].filter(Boolean).join(' + ')}{o.status === 'awaiting_payment' ? ', not paid yet' : ', nothing taken'}</span>
                          ) : (
                            <div className="flex flex-wrap gap-1">
                              {o.amount_due > 0 && <Chip tone="teal">{rs(o.amount_due)} money</Chip>}
                              {o.points_used > 0 && <Chip tone="blue">{n(o.points_used)} points</Chip>}
                            </div>
                          )}
                          {o.payment_id && <div className="mt-1 font-mono text-[11px] text-gray-500">{o.payment_id}</div>}
                        </td>
                        <td className={`${tdClass} min-w-[12rem]`}>
                          <Chip tone={ORDER[o.status].tone}>{ORDER[o.status].label}</Chip>
                          {o.note && <p className="mt-1 text-xs text-gray-500">{o.note}</p>}
                        </td>
                        <td className={`${tdClass} text-right`}>
                          {(o.status === 'delivered' || o.status === 'refund_due') && <Kebab label={`Actions for order by ${o.email}`} items={[{ label: 'Mark as refunded…', danger: true, onSelect: () => setDialog({ kind: 'refund', order: o }) }]} />}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Card>
        </>
      )}

      {dialog?.kind === 'rules' && rules && <RulesModal rules={rules} onClose={() => setDialog(null)}
        onSave={(r) => run('Rules saved.', () => db.rpc('benefitx_admin_gs_settings', { p_open: r.open, p_money_on: r.money_on, p_points_per_rupee: r.points_per_rupee, p_max_points_pct: r.max_points_pct, p_month_cap: r.month_cap }))} />}
      {dialog?.kind === 'product' && rules && <ProductModal product={dialog.product} rules={rules} onClose={() => setDialog(null)}
        onSave={(v) => run(dialog.product ? 'Gift card saved.' : 'Gift card added. Now add its card values.', () => (dialog.product
          ? db.from('benefitx_gs_products').update(v).eq('id', dialog.product.id)
          : db.from('benefitx_gs_products').insert(v)))} />}
      {dialog?.kind === 'value' && rules && <ValueModal product={dialog.product} value={dialog.value} rules={rules} onClose={() => setDialog(null)}
        onSave={(face, price) => run(dialog.value ? 'Price saved.' : 'Card value added. Now add codes for it.', () => (dialog.value
          ? db.from('benefitx_gs_denoms').update({ price }).eq('id', dialog.value.id)
          : db.from('benefitx_gs_denoms').insert({ product_id: dialog.product.id, face_value: face, price })))} />}
      {dialog?.kind === 'codes' && <CodesModal title={`Add codes: ${dialog.product.brand} ${rs(dialog.value.face_value)}`} onClose={() => setDialog(null)}
        onSave={async (codes, expires) => {
          setError(''); setSuccess('');
          try {
            const { data, error: e } = await db.rpc('benefitx_admin_gs_add_codes', { p_value: dialog.value.id, p_codes: codes, p_expires: expires });
            check(e);
            await load();
            setSuccess(`${n(data.added)} ${data.added === 1 ? 'code' : 'codes'} added${data.already_there ? `, ${n(data.already_there)} were already there` : ''}. ${n(data.in_stock)} in stock now.`);
            setDialog(null);
          } catch (err) { setError((err as Error).message); }
        }} />}
      {dialog?.kind === 'refund' && <NoteModal
        title={`Mark as refunded: ${dialog.order.brand} ${rs(dialog.order.face_value)}`}
        action="Mark as refunded"
        body={dialog.order.status === 'refund_due'
          ? `First refund ${rs(dialog.order.amount_due)} in Razorpay${dialog.order.payment_id ? ` (payment ${dialog.order.payment_id})` : ''}. This only records that you did. Points were already returned.`
          : `${dialog.order.amount_due > 0 ? `First refund ${rs(dialog.order.amount_due)} in Razorpay. ` : ''}The card's code is retired on our side${dialog.order.points_used > 0 ? ` and ${n(dialog.order.points_used)} points go back to the buyer` : ''}. The buyer has already seen the code, so do this only when the brand has cancelled the card or it never worked.`}
        onClose={() => setDialog(null)}
        onConfirm={(note) => run('Order marked as refunded.', () => db.rpc('benefitx_admin_gs_order_refunded', { p_order: dialog.order.id, p_note: note }))} />}
      {dialog?.kind === 'confirm' && <ConfirmModal title={dialog.title} body={dialog.body} action={dialog.action} onClose={() => setDialog(null)}
        onConfirm={() => run(dialog.done, dialog.work)} />}
    </BenefitxLayout>
  );
}
