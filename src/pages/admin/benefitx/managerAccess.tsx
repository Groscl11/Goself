import { ReactNode, useEffect, useState } from 'react';
import { Navigate } from 'react-router-dom';
import {
  Briefcase, CreditCard, Gift, Image, Inbox, LineChart, Megaphone, Percent, Search, Share2, ShoppingBag, Tags, Ticket, UserCheck, Wallet,
} from 'lucide-react';
import { useAuth } from '../../../contexts/AuthContext';
import { supabase } from '../../../lib/supabase';
import { DashboardLayout } from '../../../components/layouts/DashboardLayout';
import { adminMenuItems } from '../adminMenuItems';

// BenefitX managers: Goself sign-ins that are not admins but may run some BenefitX sections. The database decides
// (benefitx_my_access, benefitx_can_any); this file only picks the menu and keeps people off screens they cannot use.

export type Scope =
  | 'offers' | 'brands' | 'banners' | 'deals' | 'cards' | 'card_offers' | 'gift_cards' | 'gift_card_history' | 'gift_store'
  | 'cashback' | 'rewards' | 'referrals' | 'employees' | 'searches' | 'overview' | 'enquiries';

export interface Section {
  scope: Scope; label: string; path: string; icon: ReactNode; group: 'Offers and content' | 'Gift cards' | 'Members and money' | 'Reports';
  hint: string; caution?: string;
}

export const SECTIONS: Section[] = [
  { scope: 'offers', group: 'Offers and content', label: 'Add offers', path: '/admin/benefitx/offers', icon: <Tags className="w-5 h-5" />, hint: 'Add brand offers, edit them, mark them checked, put them live or pause them.' },
  { scope: 'brands', group: 'Offers and content', label: 'Brands', path: '/admin/benefitx/brands', icon: <Image className="w-5 h-5" />, hint: 'Logo, tagline, description and website on each brand page.' },
  { scope: 'banners', group: 'Offers and content', label: 'Banners', path: '/admin/benefitx/banners', icon: <Megaphone className="w-5 h-5" />, hint: 'Upload, schedule, reorder and pause banners on the site.' },
  { scope: 'deals', group: 'Offers and content', label: 'Deals', path: '/admin/benefitx/deals', icon: <Percent className="w-5 h-5" />, hint: 'Sales events and bank offers on the Deals page.' },
  { scope: 'cards', group: 'Offers and content', label: 'Cards', path: '/admin/benefitx/cards', icon: <CreditCard className="w-5 h-5" />, hint: 'Credit and debit cards listed on the site.' },
  { scope: 'card_offers', group: 'Offers and content', label: 'Card offers', path: '/admin/benefitx/card-offers', icon: <Ticket className="w-5 h-5" />, hint: 'Bank and card offers, their sources and checks.' },
  { scope: 'gift_cards', group: 'Gift cards', label: 'Gift cards', path: '/admin/benefitx/gift-cards', icon: <CreditCard className="w-5 h-5" />, hint: 'Gift card brands, platforms and discount rates.' },
  { scope: 'gift_card_history', group: 'Gift cards', label: 'Gift card history', path: '/admin/benefitx/gift-card-history', icon: <LineChart className="w-5 h-5" />, hint: 'Past gift card rates; hide wrong data points.' },
  { scope: 'gift_store', group: 'Gift cards', label: 'Gift store', path: '/admin/benefitx/gift-store', icon: <ShoppingBag className="w-5 h-5" />, hint: 'Gift store products, card values, stock and codes.', caution: 'Can add or void gift card codes and mark orders refunded.' },
  { scope: 'rewards', group: 'Members and money', label: 'Rewards store', path: '/admin/benefitx/rewards', icon: <Gift className="w-5 h-5" />, hint: 'Points settings, store items, redemptions and contests.', caution: 'Can add or remove points for any member.' },
  { scope: 'referrals', group: 'Members and money', label: 'Referrals', path: '/admin/benefitx/referrals', icon: <Share2 className="w-5 h-5" />, hint: 'Referral report, milestones and awards.', caution: 'Sees who referred whom.' },
  { scope: 'cashback', group: 'Members and money', label: 'Cashback', path: '/admin/benefitx/cashback', icon: <Wallet className="w-5 h-5" />, hint: 'Cashback networks, programmes and transactions.', caution: 'Can confirm cashback and mark it paid.' },
  { scope: 'employees', group: 'Members and money', label: 'Employees', path: '/admin/benefitx/employees', icon: <UserCheck className="w-5 h-5" />, hint: 'Signed-up members and their alerts.', caution: 'Sees members\u2019 email addresses.' },
  { scope: 'enquiries', group: 'Members and money', label: 'Enquiries', path: '/admin/benefitx/enquiries', icon: <Inbox className="w-5 h-5" />, hint: 'Messages and tickets people send to BenefitX.', caution: 'Sees names, emails and messages.' },
  { scope: 'overview', group: 'Reports', label: 'Overview', path: '/admin/benefitx/overview', icon: <Briefcase className="w-5 h-5" />, hint: 'Headline numbers for BenefitX.' },
  { scope: 'searches', group: 'Reports', label: 'Searches', path: '/admin/benefitx/searches', icon: <Search className="w-5 h-5" />, hint: 'What people search for on the site.' },
];
export const SECTION_GROUPS = ['Offers and content', 'Gift cards', 'Members and money', 'Reports'] as const;

export interface Access { admin: boolean; sections: Scope[] }
const NONE: Access = { admin: false, sections: [] };
export const can = (a: Access, s: Scope) => a.admin || a.sections.includes(s);

let cached: { user: string; access: Access } | null = null;

export function useBenefitxAccess(): { access: Access; loading: boolean; signedIn: boolean } {
  const { profile, loading: authLoading } = useAuth();
  const uid = profile?.id ?? null;
  const [state, setState] = useState<{ user: string; access: Access } | null>(cached && cached.user === uid ? cached : null);

  useEffect(() => {
    if (!uid || (state && state.user === uid)) return;
    let gone = false;
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    (supabase as any).rpc('benefitx_my_access').then(({ data, error }: { data: Partial<Access> | null; error: unknown }) => {
      if (gone) return;
      cached = { user: uid, access: error || !data ? NONE : { admin: !!data.admin, sections: (data.sections ?? []) as Scope[] } };
      setState(cached);
    });
    return () => { gone = true; };
  }, [uid, state]);

  if (authLoading) return { access: NONE, loading: true, signedIn: false };
  if (!uid) return { access: NONE, loading: false, signedIn: false };
  if (!state || state.user !== uid) return { access: NONE, loading: true, signedIn: true };
  return { access: state.access, loading: false, signedIn: true };
}

const Spinner = () => (
  <div className="min-h-screen flex items-center justify-center">
    <div className="inline-block animate-spin rounded-full h-8 w-8 border-b-2 border-blue-600" />
  </div>
);

/** Lets admins in, and managers who hold this section. */
export function BenefitxAccessRoute({ scope, children }: { scope: Scope; children: ReactNode }) {
  const { access, loading, signedIn } = useBenefitxAccess();
  if (loading) return <Spinner />;
  if (!signedIn) return <Navigate to="/login" replace />;
  if (!can(access, scope)) return <Navigate to="/unauthorized" replace />;
  return <>{children}</>;
}

export function managerMenu(access: Access) {
  return SECTIONS.filter((s) => can(access, s.scope)).map(({ label, path, icon }) => ({ label, path, icon, section: 'BenefitX' }));
}

/** The admin layout, with only the manager's sections in the menu when the person is not an admin. */
export function BenefitxLayout({ children }: { children: ReactNode }) {
  const { access } = useBenefitxAccess();
  return <DashboardLayout menuItems={access.admin ? adminMenuItems : managerMenu(access)} title="BenefitX">{children}</DashboardLayout>;
}

/** /admin/benefitx/manage: the link to give managers. Sends them to their first section. */
export function BenefitxManageHome() {
  const { access, loading, signedIn } = useBenefitxAccess();
  if (loading) return <Spinner />;
  if (!signedIn) return <Navigate to="/login" replace />;
  if (access.admin) return <Navigate to="/admin/benefitx/managers" replace />;
  const first = SECTIONS.find((s) => can(access, s.scope));
  return <Navigate to={first ? first.path : '/unauthorized'} replace />;
}

/** After sign-in, a member who is also a BenefitX manager goes to their BenefitX sections; other members to /member. */
export function MemberOrBenefitxManager() {
  const { access, loading } = useBenefitxAccess();
  if (loading) return <Spinner />;
  return <Navigate to={access.sections.length > 0 ? '/admin/benefitx/manage' : '/member'} replace />;
}
