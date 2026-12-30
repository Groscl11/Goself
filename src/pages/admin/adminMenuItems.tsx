import { LayoutDashboard, Building2, Award, Gift, Users, Settings, BarChart3, Ticket, Zap, ShoppingCart, Store, Layers, RefreshCw, GitBranch, Globe, TrendingUp, CreditCard, BadgeCheck, ShieldCheck, Briefcase, Tags, Landmark, UserCheck, Search, Share2, Inbox, ShoppingBag, Percent, Image, LineChart, Wallet, Megaphone } from 'lucide-react';

export const adminMenuItems = [
  {
    label: 'Dashboard',
    path: '/admin',
    icon: <LayoutDashboard className="w-5 h-5" />,
  },
  {
    label: 'Store Installations',
    path: '/admin/store-installations',
    icon: <Store className="w-5 h-5" />,
  },
  {
    label: 'Clients',
    path: '/admin/clients',
    icon: <Building2 className="w-5 h-5" />,
  },
  {
    label: 'Brands',
    path: '/admin/brands',
    icon: <Award className="w-5 h-5" />,
  },
  {
    label: 'Brand Claims',
    path: '/admin/brand-associations',
    icon: <BadgeCheck className="w-5 h-5" />,
  },
  {
    label: 'Rewards',
    path: '/admin/rewards',
    icon: <Gift className="w-5 h-5" />,
  },
  {
    label: 'Marketplace Approvals',
    path: '/admin/marketplace-approvals',
    icon: <ShieldCheck className="w-5 h-5" />,
  },
  {
    label: 'Reward Allocations',
    path: '/admin/rewards/allocations',
    icon: <Layers className="w-5 h-5" />,
  },
  {
    label: 'Brand Redemptions',
    path: '/admin/brand-redemptions',
    icon: <RefreshCw className="w-5 h-5" />,
  },
  {
    label: 'Membership Programs',
    path: '/admin/membership-programs',
    icon: <Ticket className="w-5 h-5" />,
  },
  {
    label: 'Campaign Rules',
    path: '/admin/campaign-rules',
    icon: <Zap className="w-5 h-5" />,
  },
  {
    label: 'Network Rules',
    path: '/admin/network-rules',
    icon: <GitBranch className="w-5 h-5" />,
  },
  {
    label: 'Orders',
    path: '/admin/orders',
    icon: <ShoppingCart className="w-5 h-5" />,
  },
  {
    label: 'Transactions',
    path: '/admin/transactions',
    icon: <BarChart3 className="w-5 h-5" />,
  },
  {
    label: 'Users',
    path: '/admin/users',
    icon: <Users className="w-5 h-5" />,
  },
  {
    label: 'Global Users',
    path: '/admin/global-users',
    icon: <Globe className="w-5 h-5" />,
  },
  {
    label: 'Referral Analytics',
    path: '/admin/referral-analytics',
    icon: <TrendingUp className="w-5 h-5" />,
  },
  {
    label: 'Billing',
    path: '/admin/billing',
    icon: <CreditCard className="w-5 h-5" />,
  },
  {
    label: 'Settings',
    path: '/admin/settings',
    icon: <Settings className="w-5 h-5" />,
  },
  // BenefitX: corporate-employee offers channel, run on RewardHub offers and codes.
  {
    label: 'Overview',
    path: '/admin/benefitx/overview',
    icon: <Briefcase className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Listings',
    path: '/admin/benefitx/listings',
    icon: <Tags className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Employers',
    path: '/admin/benefitx/employers',
    icon: <Landmark className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Employees',
    path: '/admin/benefitx/employees',
    icon: <UserCheck className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Searches',
    path: '/admin/benefitx/searches',
    icon: <Search className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Referrals',
    path: '/admin/benefitx/referrals',
    icon: <Share2 className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Rewards store',
    path: '/admin/benefitx/rewards',
    icon: <Gift className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Gift cards',
    path: '/admin/benefitx/gift-cards',
    icon: <CreditCard className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Gift card history',
    path: '/admin/benefitx/gift-card-history',
    icon: <LineChart className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Gift store',
    path: '/admin/benefitx/gift-store',
    icon: <ShoppingBag className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Deals',
    path: '/admin/benefitx/deals',
    icon: <Percent className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Brand profiles',
    path: '/admin/benefitx/brands',
    icon: <Image className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Cashback',
    path: '/admin/benefitx/cashback',
    icon: <Wallet className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Banners',
    path: '/admin/benefitx/banners',
    icon: <Megaphone className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Add offers',
    path: '/admin/benefitx/offers',
    icon: <Tags className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Managers',
    path: '/admin/benefitx/managers',
    icon: <ShieldCheck className="w-5 h-5" />,
    section: 'BenefitX',
  },
  {
    label: 'Enquiries',
    path: '/admin/benefitx/enquiries',
    icon: <Inbox className="w-5 h-5" />,
    section: 'BenefitX',
  },
];
