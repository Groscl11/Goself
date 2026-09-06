import { useState, useEffect } from 'react';
import { AlertTriangle, CheckCircle2, ExternalLink, X } from 'lucide-react';
import { supabase } from '../../lib/supabase';

/**
 * Tells the merchant whether the "Affiliate Attribution Tracking" theme app
 * embed is actually switched on, and gets them to it in one click if not.
 *
 * Why this exists: click tracking runs on a Web Pixel and needs no merchant
 * action, but linking a completed ORDER back to the link that drove it needs
 * the theme embed (Web Pixels can't touch the cart, and their
 * checkout_completed event doesn't fire on third-party checkouts like
 * Fastrr/GoKwik). Without it, partners show clicks but zero orders — which
 * looks like a bug rather than a missing setup step.
 *
 * Detection is via a heartbeat the embed itself sends (see
 * track-embed-heartbeat). Reading the theme server-side would need the
 * read_themes scope, which forces a re-consent screen on every install.
 */

// Considered live if the storefront reported in within this window. Generous
// because a low-traffic store may simply have had no visitors today.
const STALE_AFTER_DAYS = 7;

interface Props {
  clientId: string;
}

export function AttributionEmbedStatus({ clientId }: Props) {
  const [shopDomain, setShopDomain] = useState<string | null>(null);
  const [lastSeen, setLastSeen] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [dismissed, setDismissed] = useState(false);

  useEffect(() => {
    let cancelled = false;
    (async () => {
      if (!clientId) return;
      const { data } = await supabase
        .from('store_installations')
        .select('shop_domain, attribution_embed_last_seen_at')
        .eq('client_id', clientId)
        .eq('installation_status', 'active')
        .maybeSingle();
      if (cancelled) return;
      setShopDomain(data?.shop_domain ?? null);
      setLastSeen(data?.attribution_embed_last_seen_at ?? null);
      setLoading(false);
    })();
    return () => { cancelled = true; };
  }, [clientId]);

  if (loading || dismissed || !shopDomain) return null;

  const isLive = lastSeen
    ? Date.now() - new Date(lastSeen).getTime() < STALE_AFTER_DAYS * 24 * 60 * 60 * 1000
    : false;

  // Drops the merchant straight into the theme editor's App embeds panel.
  const themeEditorUrl = `https://admin.shopify.com/store/${shopDomain.replace('.myshopify.com', '')}/themes/current/editor?context=apps`;

  if (isLive) {
    return (
      <div className="flex items-center gap-2 text-xs text-green-700 bg-green-50 border border-green-200 rounded-lg px-3 py-2">
        <CheckCircle2 className="w-3.5 h-3.5 flex-shrink-0" />
        <span>
          Order attribution is active — purchases are being linked back to the link that drove them.
        </span>
      </div>
    );
  }

  return (
    <div className="bg-amber-50 border border-amber-200 rounded-xl px-4 py-3">
      <div className="flex items-start gap-3">
        <div className="h-8 w-8 rounded-lg bg-amber-100 flex items-center justify-center shrink-0">
          <AlertTriangle className="h-4 w-4 text-amber-700" />
        </div>
        <div className="min-w-0 flex-1">
          <p className="text-sm font-medium text-gray-900">
            Order tracking isn’t switched on yet
          </p>
          <p className="text-xs text-gray-600 mt-1 leading-relaxed">
            Clicks on your links are being counted, but completed orders can’t be linked back to a
            partner until the attribution block is enabled on your theme. Partners will show clicks
            with zero orders until then.
          </p>
          <p className="text-xs text-gray-500 mt-2 leading-relaxed">
            In the theme editor, open <strong>App embeds</strong> and turn on{' '}
            <strong>Affiliate Attribution Tracking</strong>, then Save.
          </p>
          <a
            href={themeEditorUrl}
            target="_blank"
            rel="noopener noreferrer"
            className="mt-2.5 inline-flex items-center gap-1.5 text-xs font-medium bg-gray-900 text-white px-3 py-1.5 rounded-lg hover:bg-gray-800"
          >
            Open theme editor <ExternalLink className="w-3 h-3" />
          </a>
        </div>
        <button
          onClick={() => setDismissed(true)}
          className="text-gray-400 hover:text-gray-600 p-1 shrink-0"
          title="Hide for now"
        >
          <X className="w-3.5 h-3.5" />
        </button>
      </div>
    </div>
  );
}
