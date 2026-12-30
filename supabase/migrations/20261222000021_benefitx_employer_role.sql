-- BenefitX Employer / HR portal, part 1: a new Goself role for HR people at a BenefitX employer.
-- Kept in its own migration: a new enum value can't be used in the transaction that adds it.
ALTER TYPE public.user_role ADD VALUE IF NOT EXISTS 'employer';
