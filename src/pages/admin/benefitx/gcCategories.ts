import { CATEGORIES, CATEGORY_LABEL } from './benefitxApi';

// Gift card brands have two categories more than offers, deals and the gift store (migration 20261222000041).
// Kept here so the shared category list in benefitxApi.ts stays as it is.
export const GC_CATEGORIES = [...CATEGORIES.filter((c) => c !== 'other'), 'jewellery', 'entertainment', 'other'] as const;
export type GcCategory = (typeof CATEGORIES)[number] | 'jewellery' | 'entertainment';
export const GC_CATEGORY_LABEL: Record<GcCategory, string> = { ...CATEGORY_LABEL, jewellery: 'Jewellery', entertainment: 'Entertainment' };
