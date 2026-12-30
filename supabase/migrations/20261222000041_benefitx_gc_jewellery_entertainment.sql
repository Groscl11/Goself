-- BenefitX gift card comparison: two more brand categories, jewellery and entertainment.
-- Only benefitx_gc_brands changes. Offer listings, deals and the gift store keep their own category lists.
-- The 10 jewellery and entertainment brands added with db/gc-brands-platforms.sql (web repo) move out of "other".

ALTER TABLE public.benefitx_gc_brands DROP CONSTRAINT IF EXISTS benefitx_gc_brands_category_check;
ALTER TABLE public.benefitx_gc_brands ADD CONSTRAINT benefitx_gc_brands_category_check
  CHECK (category IN ('shopping', 'travel', 'food', 'electronics', 'health', 'finance', 'jewellery', 'entertainment', 'other'));

UPDATE public.benefitx_gc_brands SET category = 'jewellery'
WHERE category = 'other' AND slug IN ('tanishq', 'caratlane', 'kalyan-jewellers', 'malabar-gold', 'joyalukkas');
UPDATE public.benefitx_gc_brands SET category = 'entertainment'
WHERE category = 'other' AND slug IN ('google-play', 'bookmyshow', 'pvr-inox', 'apple-app-store', 'spotify');
