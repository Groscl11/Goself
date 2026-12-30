import { Suspense, lazy, useEffect, useState } from 'react';
import { BrowserRouter, Routes, Route, Navigate } from 'react-router-dom';
import { AuthProvider, useAuth } from './contexts/AuthContext';
import { ThemeProvider } from './context/ThemeContext';
import { ProtectedRoute } from './components/ProtectedRoute';
import { RoleBasedRoute } from './components/RoleBasedRoute';
import { PublicRoute } from './components/PublicRoute';
import { Login } from './pages/Login';
import ShopifyCallback from './pages/auth/ShopifyCallback';
import ShopifyLanding from './pages/auth/ShopifyLanding';
import ShopifyInstall from './pages/auth/ShopifyInstall';
import { Signup } from './pages/Signup';
import { ClientRegistration } from './pages/public/ClientRegistration';
import { ProgramDiscovery } from './pages/public/ProgramDiscovery';
import { RewardRedemption } from './pages/public/RewardRedemption';
import ClaimReward from './pages/public/ClaimReward';
import RedeemRewards from './pages/public/RedeemRewards';
import ClaimPage from './pages/public/ClaimPage';
import { RedemptionSuccess } from './pages/public/RedemptionSuccess';
import { AdminDashboard } from './pages/admin/AdminDashboard';
import { AdminRewards } from './pages/admin/AdminRewards';
import { AdminBrands } from './pages/admin/AdminBrands';
import { BrandDetail } from './pages/admin/BrandDetail';
import { BrandForm } from './pages/admin/BrandForm';
import { AdminClients } from './pages/admin/AdminClients';
import { ClientDetail } from './pages/admin/ClientDetail';
import { ClientForm } from './pages/admin/ClientForm';
import { AdminUsers } from './pages/admin/AdminUsers';
import { UserDetail } from './pages/admin/UserDetail';
import { UserForm } from './pages/admin/UserForm';
import { RewardAllocations } from './pages/admin/RewardAllocations';
import Transactions from './pages/admin/Transactions';
import { MembershipPrograms } from './pages/admin/MembershipPrograms';
import { MembershipProgramForm } from './pages/admin/MembershipProgramForm';
import { CampaignRules } from './pages/admin/CampaignRules';
import { AdminOrders } from './pages/admin/AdminOrders';
import { ClientDashboard } from './pages/client/ClientDashboard';
import { Members } from './pages/client/Members';
import { MemberDetail } from './pages/client/MemberDetail';
import { MemberForm } from './pages/client/MemberForm';
import { ImportMembers } from './pages/client/ImportMembers';
import LoyaltyProgram from './pages/client/LoyaltyProgram';
import { RewardsMarketplace } from './pages/client/RewardsMarketplace';
import { MembershipManagement } from './pages/client/MembershipManagement';
import { CreateMembershipProgram } from './pages/client/CreateMembershipProgram';
import { ClientRewards } from './pages/client/ClientRewards';
import { Integrations } from './pages/client/Integrations';
import { Reports } from './pages/client/Reports';
import { MessageTemplates } from './pages/client/MessageTemplates';
import CommunicationLogs from './pages/client/CommunicationLogs';
import CampaignTriggerLogs from './pages/client/CampaignTriggerLogs';
import { Settings as ClientSettings } from './pages/client/Settings';
import { Orders } from './pages/client/Orders';
import { ShopifyWidgets } from './pages/client/ShopifyWidgets';
import WidgetManagement from './pages/client/WidgetManagement';
import WidgetConfigurations from './pages/client/WidgetConfigurations';
import { TokenizedLinks } from './pages/client/TokenizedLinks';
import { BrandDashboard } from './pages/brand/BrandDashboard';
import { BrandRewards } from './pages/brand/BrandRewards';
import { BrandRewardForm } from './pages/brand/BrandRewardForm';
import { BrandVouchers } from './pages/brand/BrandVouchers';
import { BrandAnalytics } from './pages/brand/BrandAnalytics';
import { BrandDirectory } from './pages/brand/BrandDirectory';
import { BrandProfileView } from './pages/brand/BrandProfileView';
import { BrandCollaborations } from './pages/brand/BrandCollaborations';
import { MemberPortal } from './pages/member/MemberPortal';
import { MemberMemberships } from './pages/member/MemberMemberships';
import { MemberRewards } from './pages/member/MemberRewards';
import { MemberVouchers } from './pages/member/MemberVouchers';
import { MemberSettings } from './pages/member/MemberSettings';
import MemberLoyaltyPoints from './pages/member/LoyaltyPoints';
import { AdminSettings } from './pages/admin/AdminSettings';
import { NetworkRewardRules } from './pages/admin/NetworkRewardRules';
import { GlobalUsers } from './pages/admin/GlobalUsers';
import { ReferralAnalytics } from './pages/admin/ReferralAnalytics';
import { ClientSubscriptionManager } from './pages/admin/ClientSubscriptionManager';
import { FeatureFlagPanel } from './pages/admin/FeatureFlagPanel';
import { PlanBilling } from './pages/client/PlanBilling';
import AdminBilling from './pages/admin/AdminBilling';
import { BrandSettings } from './pages/brand/BrandSettings';
import { LoyaltyMembers } from './pages/client/LoyaltyMembers';
import { LoyaltyTransactions } from './pages/client/LoyaltyTransactions';
import { ReferralTracking } from './pages/client/ReferralTracking';
import { LoyaltyConfiguration } from './pages/client/LoyaltyConfiguration';
import RewardsCatalog from './pages/client/RewardsCatalog';
import { BrandRedemptions } from './pages/client/BrandRedemptions';
import { ReferFriend } from './pages/member/ReferFriend';
import { StoreInstallations } from './pages/admin/StoreInstallations';
import { AdminBrandRedemptions } from './pages/admin/AdminBrandRedemptions';
import { AdminBrandAssociations } from './pages/admin/AdminBrandAssociations';
import { AdminMarketplaceApprovals } from './pages/admin/AdminMarketplaceApprovals';
import { BenefitxOverview } from './pages/admin/benefitx/BenefitxOverview';
import { BenefitxListings } from './pages/admin/benefitx/BenefitxListings';
import { BenefitxEmployers } from './pages/admin/benefitx/BenefitxEmployers';
import { BenefitxEmployees } from './pages/admin/benefitx/BenefitxEmployees';
import { BenefitxSearches } from './pages/admin/benefitx/BenefitxSearches';
import { BenefitxReferrals } from './pages/admin/benefitx/BenefitxReferrals';
import { BenefitxRewards } from './pages/admin/benefitx/BenefitxRewards';
import { BenefitxEnquiries } from './pages/admin/benefitx/BenefitxEnquiries';
import { BenefitxGiftCards } from './pages/admin/benefitx/BenefitxGiftCards';
import { BenefitxGcHistory } from './pages/admin/benefitx/BenefitxGcHistory';
import { BenefitxGiftStore } from './pages/admin/benefitx/BenefitxGiftStore';
import { BenefitxDeals } from './pages/admin/benefitx/BenefitxDeals';
import { BenefitxBrands } from './pages/admin/benefitx/BenefitxBrands';
import { BenefitxCards } from './pages/admin/benefitx/BenefitxCards';
import { BenefitxCardOffers } from './pages/admin/benefitx/BenefitxCardOffers';
import { BenefitxCashback } from './pages/admin/benefitx/BenefitxCashback';
import { BenefitxBanners } from './pages/admin/benefitx/BenefitxBanners';
import { BenefitxManagers } from './pages/admin/benefitx/BenefitxManagers';
import { BenefitxManagerOffers } from './pages/admin/benefitx/BenefitxManagerOffers';
import { BenefitxAccessRoute, BenefitxManageHome, MemberOrBenefitxManager } from './pages/admin/benefitx/managerAccess';
import { EmployerUsage, EmployerInvite, EmployerAnnouncements, EmployerRequests } from './pages/employer/EmployerPortal';
import { BenefitxStore, BenefitxBrand } from './pages/client/BenefitxStore';

const OffersPage = lazy(() => import('./pages/client/OffersPage'));
const LoyaltyProgramPage = lazy(() => import('./pages/client/LoyaltyProgramPage'));
const CampaignsPage = lazy(() => import('./pages/client/CampaignsPage'));
const AffiliatesPage = lazy(() => import('./pages/client/AffiliatesPage'));
const CouponCodesPage = lazy(() => import('./pages/client/CouponCodesPage'));
const UTMLinksPage = lazy(() => import('./pages/client/UTMLinksPage'));
const AttributionReportsPage = lazy(() => import('./pages/client/AttributionReportsPage'));
const AffiliateSettingsPage = lazy(() => import('./pages/client/AffiliateSettingsPage'));
const AffiliateCampaignsPage = lazy(() => import('./pages/client/AffiliateCampaignsPage'));
const PartnerLogin = lazy(() => import('./pages/partner/PartnerLogin'));
const PartnerDashboard = lazy(() => import('./pages/partner/PartnerDashboard'));
const PartnerLandingPage = lazy(() => import('./pages/partner/PartnerLandingPage'));

function LogoutRoute() {
  const { signOut } = useAuth();
  const [done, setDone] = useState(false);

  useEffect(() => {
    signOut().finally(() => setDone(true));
  }, []);

  if (!done) return null;
  return <Navigate to="/login" replace />;
}

function DashboardRouter() {
  const { profile, loading } = useAuth();

  if (loading) {
    return (
      <div className="min-h-screen flex items-center justify-center">
        <div className="text-center">
          <div className="inline-block animate-spin rounded-full h-8 w-8 border-b-2 border-blue-600"></div>
          <p className="mt-2 text-gray-600">Loading...</p>
        </div>
      </div>
    );
  }

  if (!profile) {
    return <Navigate to="/login" replace />;
  }

  switch (profile.role) {
    case 'admin':
      return <Navigate to="/admin" replace />;
    case 'client':
      return <Navigate to="/client" replace />;
    case 'brand':
      return <Navigate to="/brand" replace />;
    case 'member':
      return <MemberOrBenefitxManager />;
    case 'employer':
      return <Navigate to="/employer" replace />;
    default:
      return <Navigate to="/login" replace />;
  }
}

function App() {
  return (
    <BrowserRouter>
      <AuthProvider>
        <ThemeProvider>
        <Routes>
          <Route path="/login" element={<Login />} />
          <Route path="/signup" element={<Signup />} />
          <Route path="/auth/shopify-callback" element={<ShopifyCallback />} />
          {/* Managed-install bootstrap — Shopify App URL loads this embedded */}
          <Route path="/shopify/install" element={<ShopifyInstall />} />
          <Route path="/join/:clientSlug" element={<PublicRoute><ClientRegistration /></PublicRoute>} />
          <Route path="/join/:clientSlug/programs" element={<ProgramDiscovery />} />
          {/* Partner portal — public routes */}
          <Route path="/partner/:slug" element={<Suspense fallback={null}><PartnerLogin /></Suspense>} />
          <Route path="/partner/:slug/landing" element={<Suspense fallback={null}><PartnerLandingPage /></Suspense>} />
          <Route path="/partner/:slug/dashboard" element={<Suspense fallback={null}><PartnerDashboard /></Suspense>} />
          <Route path="/redeem" element={<RewardRedemption />} />
          <Route path="/redeem/:token" element={<RedeemRewards />} />
          <Route path="/claim/:token" element={<ClaimReward />} />
          <Route path="/claim-rewards" element={<ClaimPage />} />
          <Route path="/redemption-success" element={<RedemptionSuccess />} />

          <Route path="/admin" element={<RoleBasedRoute allowedRoles={['admin']}><AdminDashboard /></RoleBasedRoute>} />
          <Route path="/admin/store-installations" element={<RoleBasedRoute allowedRoles={['admin']}><StoreInstallations /></RoleBasedRoute>} />
          <Route path="/admin/rewards" element={<RoleBasedRoute allowedRoles={['admin']}><AdminRewards /></RoleBasedRoute>} />
          <Route path="/admin/rewards/allocations" element={<RoleBasedRoute allowedRoles={['admin']}><RewardAllocations /></RoleBasedRoute>} />
          <Route path="/admin/brand-redemptions" element={<RoleBasedRoute allowedRoles={['admin']}><AdminBrandRedemptions /></RoleBasedRoute>} />
          <Route path="/admin/transactions" element={<RoleBasedRoute allowedRoles={['admin']}><Transactions /></RoleBasedRoute>} />
          <Route path="/admin/membership-programs" element={<RoleBasedRoute allowedRoles={['admin']}><MembershipPrograms /></RoleBasedRoute>} />
          <Route path="/admin/membership-programs/:id" element={<RoleBasedRoute allowedRoles={['admin']}><MembershipProgramForm /></RoleBasedRoute>} />
          <Route path="/admin/campaign-rules" element={<RoleBasedRoute allowedRoles={['admin']}><CampaignRules /></RoleBasedRoute>} />
          <Route path="/admin/orders" element={<RoleBasedRoute allowedRoles={['admin']}><AdminOrders /></RoleBasedRoute>} />
          <Route path="/admin/brands" element={<RoleBasedRoute allowedRoles={['admin']}><AdminBrands /></RoleBasedRoute>} />
          <Route path="/admin/brands/new" element={<RoleBasedRoute allowedRoles={['admin']}><BrandForm /></RoleBasedRoute>} />
          <Route path="/admin/brands/:id" element={<RoleBasedRoute allowedRoles={['admin']}><BrandDetail /></RoleBasedRoute>} />
          <Route path="/admin/brands/:id/edit" element={<RoleBasedRoute allowedRoles={['admin']}><BrandForm /></RoleBasedRoute>} />
          <Route path="/admin/brand-associations" element={<RoleBasedRoute allowedRoles={['admin']}><AdminBrandAssociations /></RoleBasedRoute>} />
          <Route path="/admin/clients" element={<RoleBasedRoute allowedRoles={['admin']}><AdminClients /></RoleBasedRoute>} />
          <Route path="/admin/clients/new" element={<RoleBasedRoute allowedRoles={['admin']}><ClientForm /></RoleBasedRoute>} />
          <Route path="/admin/clients/:id" element={<RoleBasedRoute allowedRoles={['admin']}><ClientDetail /></RoleBasedRoute>} />
          <Route path="/admin/clients/:id/edit" element={<RoleBasedRoute allowedRoles={['admin']}><ClientForm /></RoleBasedRoute>} />
          <Route path="/admin/clients/:id/subscription" element={<RoleBasedRoute allowedRoles={['admin']}><ClientSubscriptionManager /></RoleBasedRoute>} />
          <Route path="/admin/clients/:id/features" element={<RoleBasedRoute allowedRoles={['admin']}><FeatureFlagPanel /></RoleBasedRoute>} />
          <Route path="/admin/users" element={<RoleBasedRoute allowedRoles={['admin']}><AdminUsers /></RoleBasedRoute>} />
          <Route path="/admin/users/new" element={<RoleBasedRoute allowedRoles={['admin']}><UserForm /></RoleBasedRoute>} />
          <Route path="/admin/users/:id" element={<RoleBasedRoute allowedRoles={['admin']}><UserDetail /></RoleBasedRoute>} />
          <Route path="/admin/users/:id/edit" element={<RoleBasedRoute allowedRoles={['admin']}><UserForm /></RoleBasedRoute>} />
          <Route path="/admin/settings" element={<RoleBasedRoute allowedRoles={['admin']}><AdminSettings /></RoleBasedRoute>} />
          <Route path="/admin/network-rules" element={<RoleBasedRoute allowedRoles={['admin']}><NetworkRewardRules /></RoleBasedRoute>} />
          <Route path="/admin/global-users" element={<RoleBasedRoute allowedRoles={['admin']}><GlobalUsers /></RoleBasedRoute>} />
          <Route path="/admin/referral-analytics" element={<RoleBasedRoute allowedRoles={['admin']}><ReferralAnalytics /></RoleBasedRoute>} />
          <Route path="/admin/billing" element={<RoleBasedRoute allowedRoles={['admin']}><AdminBilling /></RoleBasedRoute>} />
          <Route path="/admin/benefitx" element={<Navigate to="/admin/benefitx/overview" replace />} />
          <Route path="/admin/benefitx/overview" element={<BenefitxAccessRoute scope="overview"><BenefitxOverview /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/listings" element={<RoleBasedRoute allowedRoles={['admin']}><BenefitxListings /></RoleBasedRoute>} />
          <Route path="/admin/benefitx/employers" element={<RoleBasedRoute allowedRoles={['admin']}><BenefitxEmployers /></RoleBasedRoute>} />
          <Route path="/admin/benefitx/employees" element={<BenefitxAccessRoute scope="employees"><BenefitxEmployees /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/searches" element={<BenefitxAccessRoute scope="searches"><BenefitxSearches /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/referrals" element={<BenefitxAccessRoute scope="referrals"><BenefitxReferrals /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/rewards" element={<BenefitxAccessRoute scope="rewards"><BenefitxRewards /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/gift-cards" element={<BenefitxAccessRoute scope="gift_cards"><BenefitxGiftCards /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/gift-card-history" element={<BenefitxAccessRoute scope="gift_card_history"><BenefitxGcHistory /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/gift-store" element={<BenefitxAccessRoute scope="gift_store"><BenefitxGiftStore /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/deals" element={<BenefitxAccessRoute scope="deals"><BenefitxDeals /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/brands" element={<BenefitxAccessRoute scope="brands"><BenefitxBrands /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/cards" element={<BenefitxAccessRoute scope="cards"><BenefitxCards /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/card-offers" element={<BenefitxAccessRoute scope="card_offers"><BenefitxCardOffers /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/cashback" element={<BenefitxAccessRoute scope="cashback"><BenefitxCashback /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/banners" element={<BenefitxAccessRoute scope="banners"><BenefitxBanners /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/offers" element={<BenefitxAccessRoute scope="offers"><BenefitxManagerOffers /></BenefitxAccessRoute>} />
          <Route path="/admin/benefitx/managers" element={<RoleBasedRoute allowedRoles={['admin']}><BenefitxManagers /></RoleBasedRoute>} />
          <Route path="/admin/benefitx/manage" element={<BenefitxManageHome />} />
          <Route path="/admin/benefitx/enquiries" element={<BenefitxAccessRoute scope="enquiries"><BenefitxEnquiries /></BenefitxAccessRoute>} />
          <Route path="/admin/marketplace-approvals" element={<RoleBasedRoute allowedRoles={['admin']}><AdminMarketplaceApprovals /></RoleBasedRoute>} />
          <Route path="/logout" element={<LogoutRoute />} />
          <Route path="/client/dashboard" element={<Navigate to="/client" replace />} />
          <Route path="/client/earn-rules" element={<Navigate to="/client/loyalty-config" replace />} />
          <Route path="/client/onboarding" element={<Navigate to="/client" replace />} />
          <Route path="/client" element={<RoleBasedRoute allowedRoles={['client']}><ClientDashboard /></RoleBasedRoute>} />
          <Route path="/client/programs" element={<RoleBasedRoute allowedRoles={['client']}><MembershipManagement /></RoleBasedRoute>} />
          <Route path="/client/programs/new" element={<RoleBasedRoute allowedRoles={['client']}><CreateMembershipProgram /></RoleBasedRoute>} />
          <Route path="/client/membership-programs/:id/edit" element={<RoleBasedRoute allowedRoles={['client']}><CreateMembershipProgram /></RoleBasedRoute>} />
          <Route path="/client/members" element={<RoleBasedRoute allowedRoles={['client']}><Members /></RoleBasedRoute>} />
          <Route path="/client/members/new" element={<RoleBasedRoute allowedRoles={['client']}><MemberForm /></RoleBasedRoute>} />
          <Route path="/client/members/import" element={<RoleBasedRoute allowedRoles={['client']}><ImportMembers /></RoleBasedRoute>} />
          <Route path="/client/members/:id" element={<RoleBasedRoute allowedRoles={['client']}><MemberDetail /></RoleBasedRoute>} />
          <Route path="/client/members/:id/edit" element={<RoleBasedRoute allowedRoles={['client']}><MemberForm /></RoleBasedRoute>} />
          <Route path="/client/loyalty-points" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading...</div>}><LoyaltyProgramPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/loyalty-members" element={<RoleBasedRoute allowedRoles={['client']}><LoyaltyMembers /></RoleBasedRoute>} />
          <Route path="/client/loyalty-transactions" element={<RoleBasedRoute allowedRoles={['client']}><LoyaltyTransactions /></RoleBasedRoute>} />
          <Route path="/client/benefitx" element={<RoleBasedRoute allowedRoles={['client']}><BenefitxStore /></RoleBasedRoute>} />
          <Route path="/client/offers" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading offers...</div>}><OffersPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/rewards-catalog" element={<RoleBasedRoute allowedRoles={['client']}><RewardsCatalog /></RoleBasedRoute>} />
          <Route path="/client/brand-redemptions" element={<RoleBasedRoute allowedRoles={['client']}><BrandRedemptions /></RoleBasedRoute>} />
          <Route path="/client/referral-tracking" element={<RoleBasedRoute allowedRoles={['client']}><ReferralTracking /></RoleBasedRoute>} />
          <Route path="/client/loyalty-config" element={<RoleBasedRoute allowedRoles={['client']}><LoyaltyConfiguration /></RoleBasedRoute>} />
          <Route path="/client/loyalty-program-setup" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading...</div>}><LoyaltyProgramPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/my-rewards" element={<RoleBasedRoute allowedRoles={['client']}><ClientRewards /></RoleBasedRoute>} />
          <Route path="/client/rewards" element={<RoleBasedRoute allowedRoles={['client']}><RewardsMarketplace /></RoleBasedRoute>} />
          <Route path="/client/campaigns" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading campaigns...</div>}><CampaignsPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/campaign-logs" element={<RoleBasedRoute allowedRoles={['client']}><CampaignTriggerLogs /></RoleBasedRoute>} />
          <Route path="/client/affiliates" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading affiliates...</div>}><AffiliatesPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/attribution/coupons" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading coupon codes...</div>}><CouponCodesPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/attribution/utm" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading UTM links...</div>}><UTMLinksPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/attribution/reports" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading attribution reports...</div>}><AttributionReportsPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/affiliate/settings" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading affiliate settings...</div>}><AffiliateSettingsPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/affiliate/campaigns" element={<RoleBasedRoute allowedRoles={['client']}><Suspense fallback={<div className="p-6 text-sm text-gray-500">Loading affiliate campaigns...</div>}><AffiliateCampaignsPage /></Suspense></RoleBasedRoute>} />
          <Route path="/client/templates" element={<RoleBasedRoute allowedRoles={['client']}><MessageTemplates /></RoleBasedRoute>} />
          <Route path="/client/communications" element={<RoleBasedRoute allowedRoles={['client']}><CommunicationLogs /></RoleBasedRoute>} />
          <Route path="/client/integrations" element={<RoleBasedRoute allowedRoles={['client']}><Integrations /></RoleBasedRoute>} />
          <Route path="/client/orders" element={<RoleBasedRoute allowedRoles={['client']}><Orders /></RoleBasedRoute>} />
          <Route path="/client/widgets" element={<RoleBasedRoute allowedRoles={['client']}><ShopifyWidgets /></RoleBasedRoute>} />
          <Route path="/client/extensions" element={<RoleBasedRoute allowedRoles={['client']}><WidgetManagement /></RoleBasedRoute>} />
          <Route path="/client/widget-configs" element={<RoleBasedRoute allowedRoles={['client']}><WidgetConfigurations /></RoleBasedRoute>} />
          <Route path="/client/tokenized-links" element={<RoleBasedRoute allowedRoles={['client']}><TokenizedLinks /></RoleBasedRoute>} />
          <Route path="/client/reports" element={<RoleBasedRoute allowedRoles={['client']}><Reports /></RoleBasedRoute>} />
          <Route path="/client/settings" element={<RoleBasedRoute allowedRoles={['client']}><ClientSettings /></RoleBasedRoute>} />
          <Route path="/client/billing" element={<RoleBasedRoute allowedRoles={['client']}><PlanBilling /></RoleBasedRoute>} />
          <Route path="/brand" element={<RoleBasedRoute allowedRoles={['brand']}><BrandDashboard /></RoleBasedRoute>} />
          <Route path="/brand/benefitx" element={<RoleBasedRoute allowedRoles={['brand']}><BenefitxBrand /></RoleBasedRoute>} />
          <Route path="/employer" element={<RoleBasedRoute allowedRoles={['employer']}><EmployerUsage /></RoleBasedRoute>} />
          <Route path="/employer/invite" element={<RoleBasedRoute allowedRoles={['employer']}><EmployerInvite /></RoleBasedRoute>} />
          <Route path="/employer/announcements" element={<RoleBasedRoute allowedRoles={['employer']}><EmployerAnnouncements /></RoleBasedRoute>} />
          <Route path="/employer/requests" element={<RoleBasedRoute allowedRoles={['employer']}><EmployerRequests /></RoleBasedRoute>} />
          <Route path="/brand/rewards" element={<RoleBasedRoute allowedRoles={['brand']}><BrandRewards /></RoleBasedRoute>} />
          <Route path="/brand/rewards/new" element={<RoleBasedRoute allowedRoles={['brand']}><BrandRewardForm /></RoleBasedRoute>} />
          <Route path="/brand/vouchers" element={<RoleBasedRoute allowedRoles={['brand']}><BrandVouchers /></RoleBasedRoute>} />
          <Route path="/brand/directory" element={<RoleBasedRoute allowedRoles={['brand']}><BrandDirectory /></RoleBasedRoute>} />
          <Route path="/brand/directory/:id" element={<RoleBasedRoute allowedRoles={['brand']}><BrandProfileView /></RoleBasedRoute>} />
          <Route path="/brand/collaborations" element={<RoleBasedRoute allowedRoles={['brand']}><BrandCollaborations /></RoleBasedRoute>} />
          <Route path="/brand/analytics" element={<RoleBasedRoute allowedRoles={['brand']}><BrandAnalytics /></RoleBasedRoute>} />
          <Route path="/brand/settings" element={<RoleBasedRoute allowedRoles={['brand']}><BrandSettings /></RoleBasedRoute>} />
          <Route path="/member" element={<RoleBasedRoute allowedRoles={['member']}><MemberPortal /></RoleBasedRoute>} />
          <Route path="/member/memberships" element={<RoleBasedRoute allowedRoles={['member']}><MemberMemberships /></RoleBasedRoute>} />
          <Route path="/member/rewards" element={<RoleBasedRoute allowedRoles={['member']}><MemberRewards /></RoleBasedRoute>} />
          <Route path="/member/loyalty-points" element={<RoleBasedRoute allowedRoles={['member']}><MemberLoyaltyPoints /></RoleBasedRoute>} />
          <Route path="/member/refer" element={<RoleBasedRoute allowedRoles={['member']}><ReferFriend /></RoleBasedRoute>} />
          <Route path="/member/vouchers" element={<RoleBasedRoute allowedRoles={['member']}><MemberVouchers /></RoleBasedRoute>} />
          <Route path="/member/settings" element={<RoleBasedRoute allowedRoles={['member']}><MemberSettings /></RoleBasedRoute>} />

          <Route path="/dashboard" element={<DashboardRouter />} />
          <Route path="/" element={<ShopifyLanding />} />
          <Route path="/shopify/installed" element={<ShopifyLanding />} />

          <Route path="/unauthorized" element={
            <div className="min-h-screen flex items-center justify-center bg-gray-50">
              <div className="text-center">
                <h1 className="text-3xl font-bold text-gray-900 mb-4">Unauthorized</h1>
                <p className="text-gray-600 mb-6">You don't have permission to access this page.</p>
                <a href="/dashboard" className="text-blue-600 hover:text-blue-700 font-medium">
                  Go to Dashboard
                </a>
              </div>
            </div>
          } />

          <Route path="*" element={
            <div className="min-h-screen flex items-center justify-center bg-gray-50">
              <div className="text-center">
                <h1 className="text-3xl font-bold text-gray-900 mb-4">404 - Not Found</h1>
                <p className="text-gray-600 mb-6">The page you're looking for doesn't exist.</p>
                <a href="/dashboard" className="text-blue-600 hover:text-blue-700 font-medium">
                  Go to Dashboard
                </a>
              </div>
            </div>
          } />
        </Routes>
        </ThemeProvider>
      </AuthProvider>
    </BrowserRouter>
  );
}

export default App;
