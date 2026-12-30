import {
  LayoutDashboard,
  Users,
  Coins,
  Receipt,
  Cog,
  GitBranch,
  Tag,
  Megaphone,
  Building2,
  ScrollText,
  FileText,
  Mail,
  BarChart3,
  ShoppingCart,
  Zap,
  Settings,
  CreditCard,
  Link,
  UserCheck,
  Ticket,
  MousePointerClick,
  PieChart,
  SlidersHorizontal,
  Layers,
  Briefcase,
} from 'lucide-react';

export const clientMenuItems = [
  // ── No section: Dashboard ──────────────────────────────────────────────────
  {
    label: 'Dashboard',
    path: '/client',
    icon: <LayoutDashboard className="w-4 h-4" />,
  },

  // ── LOYALTY ───────────────────────────────────────────────────────────────
  {
    section: 'Loyalty',
    label: 'Points & Tiers',
    path: '/client/loyalty-points',
    icon: <Coins className="w-4 h-4" />,
  },
  {
    section: 'Loyalty',
    label: 'Earn Rules',
    path: '/client/loyalty-config',
    icon: <Cog className="w-4 h-4" />,
  },
  {
    section: 'Loyalty',
    label: 'Transactions',
    path: '/client/loyalty-transactions',
    icon: <Receipt className="w-4 h-4" />,
  },
  {
    section: 'Loyalty',
    label: 'Members',
    path: '/client/members',
    icon: <Users className="w-4 h-4" />,
  },

  // ── REFERRAL ──────────────────────────────────────────────────────────────
  {
    section: 'Referral',
    label: 'Referral Tracking',
    path: '/client/referral-tracking',
    icon: <GitBranch className="w-4 h-4" />,
  },

  // ── REWARDS & OFFERS ──────────────────────────────────────────────────────
  {
    section: 'Rewards & Offers',
    label: 'Offers',
    path: '/client/offers',
    icon: <Tag className="w-4 h-4" />,
  },
  {
    section: 'Rewards & Offers',
    label: 'BenefitX',
    path: '/client/benefitx',
    icon: <Briefcase className="w-4 h-4" />,
  },
  {
    section: 'Rewards & Offers',
    label: 'Campaigns',
    path: '/client/campaigns',
    icon: <Megaphone className="w-4 h-4" />,
  },
  {
    section: 'Rewards & Offers',
    label: 'Brand Network',
    path: '/client/brand-redemptions',
    icon: <Building2 className="w-4 h-4" />,
  },
  {
    section: 'Rewards & Offers',
    label: 'Campaign Logs',
    path: '/client/campaign-logs',
    icon: <ScrollText className="w-4 h-4" />,
  },

  // ── AFFILIATES & ATTRIBUTION ──────────────────────────────────────────────
  {
    section: 'Affiliates',
    label: 'Partners',
    path: '/client/affiliates',
    icon: <UserCheck className="w-4 h-4" />,
  },
  {
    section: 'Affiliates',
    label: 'Coupon Codes',
    path: '/client/attribution/coupons',
    icon: <Ticket className="w-4 h-4" />,
  },
  {
    section: 'Affiliates',
    label: 'UTM Links',
    path: '/client/attribution/utm',
    icon: <MousePointerClick className="w-4 h-4" />,
  },
  {
    section: 'Affiliates',
    label: 'Campaigns',
    path: '/client/affiliate/campaigns',
    icon: <Layers className="w-4 h-4" />,
  },
  {
    section: 'Affiliates',
    label: 'Attribution Reports',
    path: '/client/attribution/reports',
    icon: <PieChart className="w-4 h-4" />,
  },
  {
    section: 'Affiliates',
    label: 'Affiliate Settings',
    path: '/client/affiliate/settings',
    icon: <SlidersHorizontal className="w-4 h-4" />,
  },

  // ── COMMUNICATIONS ────────────────────────────────────────────────────────
  {
    section: 'Communications',
    label: 'Templates',
    path: '/client/templates',
    icon: <FileText className="w-4 h-4" />,
  },
  {
    section: 'Communications',
    label: 'Message Logs',
    path: '/client/communications',
    icon: <Mail className="w-4 h-4" />,
  },

  // ── PLATFORM ──────────────────────────────────────────────────────────────
  {
    section: 'Platform',
    label: 'Reports',
    path: '/client/reports',
    icon: <BarChart3 className="w-4 h-4" />,
  },
  {
    section: 'Platform',
    label: 'Orders',
    path: '/client/orders',
    icon: <ShoppingCart className="w-4 h-4" />,
  },
  {
    section: 'Platform',
    label: 'Integrations',
    path: '/client/integrations',
    icon: <Zap className="w-4 h-4" />,
    adminOnly: true,
  },

  // ── ACCOUNT ───────────────────────────────────────────────────────────────
  {
    section: 'Account',
    label: 'Settings',
    path: '/client/settings',
    icon: <Settings className="w-4 h-4" />,
  },
  {
    section: 'Account',
    label: 'Plan & Billing',
    path: '/client/billing',
    icon: <CreditCard className="w-4 h-4" />,
  },
];

